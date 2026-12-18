"""Local URL extraction — fetch the page and strip HTML to plain text.

The free search backends (``ddgs``, ``brave-free``, ``searxng``) are all
search-only: they return titles and snippets but cannot open a URL. Every
extract-capable provider in hermes (firecrawl, tavily, exa, parallel) is a
paid API. This provider fills that gap with a dependency-free local
extractor so a research loop can actually read the sources it finds.

Strategy is deliberately plain: stdlib ``urllib`` to fetch, stdlib
``html.parser`` to emit text. No readability model, no CSS analysis — we
drop ``script``/``style``/``noscript``/``svg``/``template`` and convert
block elements to newlines. Boilerplate (nav, footers) is kept rather than
guessed at; the tool wrapper already truncates to a char budget, and a
surprising missing paragraph is worse than some extra chrome.

Implements the :class:`agent.web_search_provider.WebSearchProvider` ABC,
extract-only.
"""

from __future__ import annotations

import logging
import re
from html.parser import HTMLParser
from typing import Any, Dict, List, Optional
from urllib import error as urllib_error
from urllib import request as urllib_request

from agent.web_search_provider import WebSearchProvider

logger = logging.getLogger(__name__)

# Wall-clock cap for a single fetch (connect + read). The dispatcher runs
# sync extract() in a worker thread, so a hung fetch cannot block the agent
# event loop — but it would still burn a turn, so keep the cap tight.
_FETCH_TIMEOUT_SECS = 20

# Reject absurd payloads before parsing; a 5 MB HTML file is not a research
# source, it is a mistake or a trap.
_MAX_DOWNLOAD_BYTES = 5 * 1024 * 1024

# Hard ceiling on extracted text per URL. The tool wrapper applies its own
# (smaller) char budget afterwards; this just bounds the parse/copy work.
_MAX_TEXT_CHARS = 400_000

_USER_AGENT = (
    "Mozilla/5.0 (compatible; hermes-local-extract/1.0; +https://github.com/NousResearch/hermes-agent)"
)

# Elements whose contents are never page text.
_SKIP_TAGS = frozenset(
    {
        "script",
        "style",
        "noscript",
        "svg",
        "template",
        "iframe",
        "object",
        "canvas",
        "audio",
        "video",
        "map",
        "select",
        "option",
    }
)

# Elements that force a line break in the emitted text. ``br`` is empty;
# the rest wrap content and so need a break both before and after.
_BLOCK_TAGS = frozenset(
    {
        "address",
        "article",
        "aside",
        "blockquote",
        "dd",
        "details",
        "div",
        "dl",
        "dt",
        "fieldset",
        "figcaption",
        "figure",
        "footer",
        "form",
        "h1",
        "h2",
        "h3",
        "h4",
        "h5",
        "h6",
        "header",
        "hr",
        "li",
        "main",
        "nav",
        "ol",
        "p",
        "pre",
        "section",
        "summary",
        "table",
        "tbody",
        "thead",
        "tfoot",
        "tr",
        "ul",
    }
)

_WS_RE = re.compile(r"[ \t\x0b\f\r]+")
_BLANK_RE = re.compile(r"\n{3,}")
_META_CHARSET_RE = re.compile(
    rb"""<meta[^>]+charset\s*=\s*["']?\s*([a-zA-Z0-9_\-]+)""", re.IGNORECASE
)


class _TextExtractor(HTMLParser):
    """Collect visible text plus the document title from an HTML stream.

    ``HTMLParser`` already unescapes entities, so ``&amp;`` arrives as
    ``&`` and we never touch the raw markup again.
    """

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.chunks: List[str] = []
        self.title_chunks: List[str] = []
        self._skip_depth = 0
        self._in_title = False

    def handle_starttag(self, tag: str, attrs: Any) -> None:
        tag = tag.lower()
        if tag in _SKIP_TAGS:
            self._skip_depth += 1
            return
        if tag == "title":
            self._in_title = True
            return
        if tag in _BLOCK_TAGS:
            self.chunks.append("\n")

    def handle_endtag(self, tag: str) -> None:
        tag = tag.lower()
        if tag in _SKIP_TAGS:
            if self._skip_depth > 0:
                self._skip_depth -= 1
            return
        if tag == "title":
            self._in_title = False
            return
        if tag in _BLOCK_TAGS:
            self.chunks.append("\n")

    def handle_data(self, data: str) -> None:
        if self._skip_depth > 0:
            return
        if self._in_title:
            self.title_chunks.append(data)
            return
        if data:
            self.chunks.append(data)

    def get_title(self) -> str:
        return _collapse_ws(" ".join(self.title_chunks)).strip()

    def get_text(self) -> str:
        raw = "".join(self.chunks)
        # Normalise horizontal whitespace, then collapse runs of blank lines.
        raw = _WS_RE.sub(" ", raw)
        raw = _BLANK_RE.sub("\n\n", raw)
        # Strip spaces that landed against newlines when we collapsed tabs.
        raw = re.sub(r" *\n *", "\n", raw)
        return raw.strip()[:_MAX_TEXT_CHARS]


def _collapse_ws(value: str) -> str:
    return _WS_RE.sub(" ", value)


def _decode_body(body: bytes, content_type: str) -> str:
    """Decode a response body, honouring the explicit charset then the meta."""
    charset: Optional[str] = None

    if content_type:
        match = re.search(r"charset\s*=\s*\"?([a-zA-Z0-9_\-]+)\"?", content_type, re.I)
        if match:
            charset = match.group(1)

    if not charset:
        head = body[:4096]
        match = _META_CHARSET_RE.search(head)
        if match:
            charset = match.group(1).decode("ascii", "replace")

    for candidate in (charset, "utf-8"):
        if not candidate:
            continue
        try:
            return body.decode(candidate)
        except (LookupError, UnicodeDecodeError):
            continue
    return body.decode("utf-8", errors="replace")


def _fetch(url: str) -> str:
    """GET *url* and return decoded HTML text. Raises on HTTP/network errors."""
    req = urllib_request.Request(
        url,
        headers={
            "User-Agent": _USER_AGENT,
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Accept-Language": "en",
        },
        method="GET",
    )
    with urllib_request.urlopen(req, timeout=_FETCH_TIMEOUT_SECS) as resp:
        content_type = resp.headers.get("Content-Type", "") or ""
        # Read at most one byte past the cap so an oversized body is detectable.
        body = resp.read(_MAX_DOWNLOAD_BYTES + 1)
        if len(body) > _MAX_DOWNLOAD_BYTES:
            raise ValueError(
                f"response larger than {_MAX_DOWNLOAD_BYTES // (1024 * 1024)} MB cap"
            )
        return _decode_body(body, content_type)


def _extract_one(url: str) -> Dict[str, Any]:
    """Extract a single URL into the legacy result-dict shape."""
    try:
        html_text = _fetch(url)
    except urllib_error.HTTPError as exc:
        return {
            "url": url,
            "title": "",
            "content": "",
            "raw_content": "",
            "metadata": {"status": exc.code},
            "error": f"HTTP {exc.code} {exc.reason}",
        }
    except Exception as exc:  # noqa: BLE001 — network stack raises many types
        logger.warning("local-extract fetch failed for %s: %s", url, exc)
        return {
            "url": url,
            "title": "",
            "content": "",
            "raw_content": "",
            "metadata": {},
            "error": f"fetch failed: {exc}",
        }

    parser = _TextExtractor()
    try:
        parser.feed(html_text)
        parser.close()
    except Exception as exc:  # noqa: BLE001 — malformed markup must not kill the batch
        logger.warning("local-extract parse failed for %s: %s", url, exc)
        return {
            "url": url,
            "title": "",
            "content": "",
            "raw_content": "",
            "metadata": {},
            "error": f"HTML parse failed: {exc}",
        }

    text = parser.get_text()
    title = parser.get_title()
    return {
        "url": url,
        "title": title,
        "content": text,
        "raw_content": text,
        "metadata": {"extractor": "local-extract"},
    }


class LocalExtractProvider(WebSearchProvider):
    """Extract-only provider that fetches and strips HTML locally.

    No API key, no third-party service. Pair with a search-only backend
    (``web.search_backend: ddgs``) to get a fully free research toolchain.
    """

    @property
    def name(self) -> str:
        return "local-extract"

    @property
    def display_name(self) -> str:
        return "Local HTML Extract (free)"

    def is_available(self) -> bool:
        """Always available — stdlib only, no credentials, no network probe."""
        return True

    def supports_search(self) -> bool:
        return False

    def supports_extract(self) -> bool:
        return True

    def extract(self, urls: List[str], **kwargs: Any) -> List[Dict[str, Any]]:
        """Fetch each URL and return cleaned text in the legacy result shape.

        Sync — the dispatcher wraps this in ``asyncio.to_thread``. Per-URL
        failures become items with ``error`` so one dead link cannot sink the
        rest of the batch. Unknown ``kwargs`` (``format``, ``include_raw``,
        ``max_chars``) are ignored on purpose.
        """
        from tools.interrupt import is_interrupted

        if is_interrupted():
            return [
                {"url": u, "title": "", "content": "", "error": "Interrupted"}
                for u in urls
            ]

        results: List[Dict[str, Any]] = []
        for url in urls:
            result = _extract_one(url)
            if result.get("error"):
                logger.info("local-extract: %s -> %s", url, result["error"])
            else:
                logger.info(
                    "local-extract: %s -> %d chars",
                    url,
                    len(result.get("content", "")),
                )
            results.append(result)
        return results

    def get_setup_schema(self) -> Dict[str, Any]:
        return {
            "name": "Local HTML Extract",
            "badge": "free",
            "tag": "No API key — fetches and strips HTML locally with stdlib.",
            "env_vars": [],
        }

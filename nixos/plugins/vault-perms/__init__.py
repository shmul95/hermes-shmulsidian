"""Keep knowledge-base writes readable by the human who owns the vault.

``write_file`` stages through ``mktemp``, which creates ``0600``. On a new
file there is no prior mode to restore, so every note the creature files lands
owner-only — and the creature runs as ``hermes`` (uid 987) or, when a run is
triggered by hand, as root. Either way the human owner cannot open the note in
Obsidian or ``git add`` it.

A ``post_tool_call`` hook is the one place we can correct this without patching
hermes or migrating the service uid: the process that just wrote the file can
always widen its own mode. When it happens to be privileged it can also hand
ownership back to whoever owns the vault root.

Scoped to the knowledge-base root on purpose — a blanket ``0664`` on every
``write_file`` would widen secrets the agent writes elsewhere.
"""

from __future__ import annotations

import logging
import os
import re
from pathlib import Path
from typing import Any, Iterable, List, Optional

logger = logging.getLogger(__name__)

# Tools that create or replace files under the knowledge base.
_WRITE_TOOLS = frozenset({"write_file", "patch"})

# ``*** Update File: path`` / ``*** Add File: path`` in a V4A patch body.
_PATCH_PATH_RE = re.compile(
    r"^\*\*\* (?:Update|Add|Delete) File:\s*(.+?)\s*$", re.MULTILINE
)

# Owner and group get read+write; everyone else gets read. The point is the
# other-read bit — that is what unblocks Obsidian and ``git add`` regardless of
# which uid performed the write.
_TARGET_MODE = 0o664


def _vault_root() -> Optional[Path]:
    raw = os.environ.get("SHMULSIDIAN_VAULT_PATH") or os.environ.get("MEMTIDE_VAULT_PATH")
    if not raw:
        return None
    try:
        return Path(raw).resolve()
    except OSError:
        return None


def _under_root(path: Path, root: Path) -> bool:
    try:
        path.relative_to(root)
        return True
    except ValueError:
        return False


def _candidate_paths(tool_name: str, args: Any) -> List[Path]:
    """Pull every filesystem path this tool call touched out of its args."""
    if not isinstance(args, dict):
        return []
    out: List[Path] = []
    for key in ("path", "file_path", "target"):
        value = args.get(key)
        if isinstance(value, str) and value:
            out.append(Path(value))
    if tool_name == "patch":
        body = args.get("patch")
        if isinstance(body, str) and body:
            out.extend(Path(m.group(1)) for m in _PATCH_PATH_RE.finditer(body))
    return out


def _existing(path: Path, root: Path) -> Iterable[Path]:
    """Resolve to a real file under *root*, tolerating relative paths and symlinks."""
    for candidate in (path, Path(os.path.expanduser(str(path)))):
        try:
            resolved = candidate.resolve()
        except OSError:
            continue
        if _under_root(resolved, root) and resolved.is_file():
            yield resolved


def _fix_one(path: Path, owner: Optional[tuple]) -> None:
    # Widen the mode first — always permitted for a file we just created.
    try:
        os.chmod(path, _TARGET_MODE)
    except OSError as exc:
        logger.debug("vault-perms: chmod %s failed: %s", path, exc)
        return

    # Hand ownership back to the vault owner when privileged. A file the human
    # cannot even chown is a file they cannot manage in git.
    if owner is not None and os.geteuid() == 0:
        try:
            os.chown(path, owner[0], owner[1])
        except OSError as exc:
            logger.debug("vault-perms: chown %s failed: %s", path, exc)


def _on_tool_call(**kwargs: Any) -> None:
    tool_name = kwargs.get("tool_name") or ""
    if tool_name not in _WRITE_TOOLS:
        return

    root = _vault_root()
    if root is None:
        return

    try:
        root_stat = root.stat()
        owner = (root_stat.st_uid, root_stat.st_gid)
    except OSError:
        owner = None

    for raw in _candidate_paths(tool_name, kwargs.get("args")):
        for path in _existing(raw, root):
            current = path.stat().st_mode & 0o777
            if current == _TARGET_MODE:
                continue
            _fix_one(path, owner)
            logger.debug("vault-perms: %s -> %s owner=%s", path, oct(_TARGET_MODE), owner)


def register(ctx) -> None:
    """Register the post-tool permission fixer."""
    ctx.register_hook("post_tool_call", _on_tool_call)

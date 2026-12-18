"""Local HTML extract plugin — free, dependency-free web_extract backend.

Installed via ``services.hermes-agent.extraPlugins`` and activated with
``plugins.enabled: [local-extract]`` (user plugins are opt-in). Pairs with
the free search-only backends so a cron research job can search *and* read
without any paid API key.
"""

from __future__ import annotations

try:
    from .provider import LocalExtractProvider
except ImportError:  # loaded as a flat file rather than a package — resolve by path
    import importlib.util
    from pathlib import Path

    _spec = importlib.util.spec_from_file_location(
        "local_extract_provider",
        Path(__file__).resolve().parent / "provider.py",
    )
    if _spec is None or _spec.loader is None:
        raise ImportError("cannot load local-extract/provider.py")
    _module = importlib.util.module_from_spec(_spec)
    _spec.loader.exec_module(_module)
    LocalExtractProvider = _module.LocalExtractProvider  # type: ignore[attr-defined]


def register(ctx) -> None:
    """Register the local extract provider with the plugin context."""
    ctx.register_web_search_provider(LocalExtractProvider())

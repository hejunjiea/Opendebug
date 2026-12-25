from pathlib import Path


def daemon_source(root: Path) -> str:
    """Return the split daemon implementation as one read-only source view.

    The 1b refactor moved command handlers out of odebugd.m into ODDaemon*.m
    modules. Source assertions and extraction helpers should see the same
    logical implementation across those translation units.
    """
    daemon = root / "src" / "daemon"
    return "\n".join(p.read_text(encoding="utf-8") for p in sorted(daemon.glob("*.m")))

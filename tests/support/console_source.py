from pathlib import Path


def console_source(root: Path) -> str:
    """Return the split console implementation as one read-only source view.

    The 1b refactor keeps the dispatcher in TANDebugConsole.m and moves command
    handlers into ODConsole*.m. Source assertions should see the same logical
    implementation across those translation units.
    """
    plugin = root / "src" / "plugin"
    files = [plugin / "TANDebugConsole.m"] + sorted(plugin.glob("ODConsole*.m"))
    return "\n".join(p.read_text(encoding="utf-8") for p in files)

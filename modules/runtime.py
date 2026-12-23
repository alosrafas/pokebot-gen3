import os
import sys
from pathlib import Path


def is_frozen() -> bool:
    """
    :return: Whether this is a packaged (e.g. PyInstaller/AppImage) build rather than a source checkout.
    """
    return bool(getattr(sys, "frozen", False))


def is_virtualenv() -> bool:
    """
    :return: Whether the program is running inside a virtualenv (True) or the global Python environment (False)
    """
    return sys.prefix != sys.base_prefix


def get_resource_path() -> Path:
    """
    :return: Root directory containing the bundled read-only resources (modules, data, sprites...)
    """
    if is_frozen():
        return Path(getattr(sys, "_MEIPASS", Path(sys.executable).resolve().parent / "_internal"))
    return Path(__file__).parent.parent


def get_base_path() -> Path:
    """
    :return: Directory for writable user data (profiles, ROMs, plugins, configs).

    In source checkouts this is the repository root. In packaged builds it is a per-user data
    directory (overridable with POKEBOT_DATA_DIR) because the application bundle itself is read-only.
    """
    if is_frozen():
        override = os.environ.get("POKEBOT_DATA_DIR")
        if override:
            base_path = Path(override).expanduser()
        elif sys.platform == "win32":
            local_app_data = os.environ.get("LOCALAPPDATA") or os.environ.get("APPDATA")
            if local_app_data:
                base_path = Path(local_app_data) / "PokebotGen3"
            else:
                base_path = Path.home() / "AppData" / "Local" / "PokebotGen3"
        elif sys.platform == "darwin":
            base_path = Path.home() / "Library" / "Application Support" / "PokebotGen3"
        else:
            xdg_data_home = os.environ.get("XDG_DATA_HOME")
            data_root = Path(xdg_data_home).expanduser() if xdg_data_home else Path.home() / ".local" / "share"
            base_path = data_root / "pokebot-gen3"
        try:
            base_path.mkdir(parents=True, exist_ok=True)
            for subdirectory in ("profiles", "roms", "plugins"):
                (base_path / subdirectory).mkdir(exist_ok=True)
        except OSError:
            pass
        return base_path
    return Path(__file__).parent.parent


def get_data_path() -> Path:
    """
    :return: A `Path` object to the `data` directory, which may be inside a read-only bundle.
    """
    return get_resource_path() / "modules" / "data"


def get_sprites_path() -> Path:
    """
    :return: A `Path` object to the `sprites` directory, which may be inside a read-only bundle.
    """
    return get_resource_path() / "modules" / "web" / "static" / "sprites"

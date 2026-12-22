"""Import profiles from, and upload saves to, an Epilogue Operator cartridge reader.

All hardware access goes through the `cartool` helper in `tools/cartool/`, which builds against the
upstream Epilogue Operator SDK from GitHub. The helper is validated for the current platform and built
automatically with CMake on first use if no compatible binary is available. Set `OPSDK_CARTOOL` to use
a specific binary and `OPSDK_PORT` to select a serial port.
"""

from __future__ import annotations

import hashlib
import json
import os
import platform
import re
import shutil
import subprocess
import tempfile
import threading
import time
from pathlib import Path
from typing import Any, Callable

from modules.profiles import Profile, create_profile, profile_directory_exists
from modules.roms import ROM, InvalidROMError, list_available_roms, load_rom_data
from modules.runtime import get_base_path, get_resource_path, is_frozen

ROMS_DIRECTORY = get_base_path() / "roms"
PROFILE_NAME_PATTERN = re.compile(r"^[-_a-zA-Z0-9 ]+$")
CARTOOL_COMPAT_VERSION = "1.0"
_cartool_path: Path | None = None


class OperatorDeviceError(RuntimeError):
    """Raised when talking to the Operator or reading/writing a cartridge fails."""


def _platform_slug() -> str:
    system = platform.system().lower()
    machine = platform.machine().lower()
    machine_aliases = {
        "amd64": "x86_64",
        "x64": "x86_64",
        "x86": "x86",
        "i386": "x86",
        "i686": "x86",
        "aarch64": "arm64",
        "arm64": "arm64",
    }
    return f"{system}-{machine_aliases.get(machine, machine)}"


def _is_usable_cartool(path: Path) -> bool:
    """Check that a binary can actually run on this platform and is new enough for the bot."""
    if not path.is_file():
        return False
    try:
        result = subprocess.run(
            [str(path), "--version"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return False
    if result.returncode != 0:
        return False
    output = result.stdout.decode("utf-8", errors="replace").strip()
    return output.startswith(f"cartool {CARTOOL_COMPAT_VERSION} ")


def _cartool_candidates(source_dir: Path, build_dir: Path) -> list[Path]:
    candidates: list[Path] = []

    def add(path: Path | None) -> None:
        if path is not None and path not in candidates:
            candidates.append(path)

    suffixes = [".exe"] if os.name == "nt" else [""]
    if is_frozen():
        for suffix in suffixes:
            add(get_resource_path() / "tools" / "cartool" / f"cartool{suffix}")
            add(get_resource_path() / "bin" / f"cartool{suffix}")

    names = {"cartool.exe", "cartool"} if os.name == "nt" else {"cartool"}
    for directory in (build_dir, source_dir / "build"):
        if directory.is_dir():
            built = [path for path in directory.rglob("*") if path.is_file() and path.name in names]
            built.sort(key=lambda path: (len(path.parts), str(path)))
            for path in built:
                add(path)

    which = shutil.which("cartool")
    if which:
        add(Path(which))
    return candidates


def _find_built_cartool(build_dir: Path) -> Path | None:
    names = {"cartool.exe"} if os.name == "nt" else {"cartool"}
    candidates = [path for path in build_dir.rglob("*") if path.is_file() and path.name in names]
    candidates.sort(key=lambda path: (len(path.parts), str(path)))
    for candidate in candidates:
        if _is_usable_cartool(candidate):
            return candidate
    return None


def _run_cmake_step(command: list[str], step: str, timeout: float) -> None:
    try:
        result = subprocess.run(command, capture_output=True, timeout=timeout, check=False)
    except subprocess.TimeoutExpired as error:
        raise OperatorDeviceError(f"CMake {step} timed out after {timeout:.0f} seconds.") from error
    except OSError as error:
        raise OperatorDeviceError(f"Could not run CMake: {error}") from error
    if result.returncode != 0:
        text = ((result.stderr or b"") + (result.stdout or b"")).decode("utf-8", errors="replace")
        lines = [line.rstrip() for line in text.splitlines() if line.strip()]
        details = "\n".join(lines[-12:]) if lines else f"exit status {result.returncode}"
        raise OperatorDeviceError(f"Could not build `cartool` ({step} failed):\n{details}")


def _build_cartool(source_dir: Path, build_dir: Path) -> Path:
    if not (source_dir / "CMakeLists.txt").is_file():
        raise OperatorDeviceError(
            f"The Operator helper source directory was not found at `{source_dir}`. "
            "Restore the `tools/cartool` folder, or set `OPSDK_CARTOOL` to a working binary."
        )
    cmake = shutil.which("cmake")
    if cmake is None:
        raise OperatorDeviceError(
            "CMake is required to build the Operator helper (`cartool`) for this platform, "
            "but `cmake` was not found on PATH. Install CMake (https://cmake.org/download/) and try again."
        )

    configure_command = [
        cmake,
        "-S",
        str(source_dir),
        "-B",
        str(build_dir),
        "-DCMAKE_BUILD_TYPE=Release",
    ]
    opsdk_dir = os.environ.get("OPSDK_DIR")
    if opsdk_dir:
        configure_command.append(f"-DOPSDK_DIR={opsdk_dir}")
    build_command = [
        cmake,
        "--build",
        str(build_dir),
        "--target",
        "cartool",
        "--config",
        "Release",
        "--parallel",
    ]

    had_existing_build = build_dir.exists()
    attempts = 2 if had_existing_build else 1
    last_error: OperatorDeviceError | None = None
    for attempt in range(attempts):
        try:
            _run_cmake_step(configure_command, "configure", 120)
            _run_cmake_step(build_command, "build", 300)
            built = _find_built_cartool(build_dir)
            if built is None:
                raise OperatorDeviceError("CMake finished, but no usable `cartool` binary was produced.")
            return built
        except OperatorDeviceError as error:
            last_error = error
            if attempt + 1 < attempts:
                shutil.rmtree(build_dir, ignore_errors=True)
                continue
            raise
    assert last_error is not None
    raise last_error


def find_cartool(force_recheck: bool = False) -> Path:
    """Return a working `cartool` binary for this platform, building it with CMake if needed."""
    global _cartool_path
    if not force_recheck and _cartool_path is not None and _cartool_path.is_file():
        return _cartool_path

    override = os.environ.get("OPSDK_CARTOOL")
    if override:
        override_path = Path(override)
        if _is_usable_cartool(override_path):
            _cartool_path = override_path
            return override_path
        raise OperatorDeviceError(
            f"`OPSDK_CARTOOL` points to `{override_path}`, but it is not a working cartool "
            f"{CARTOOL_COMPAT_VERSION} binary for this platform."
        )

    source_dir = get_base_path() / "tools" / "cartool"
    build_dir = get_base_path() / "build" / f"pokebot-{_platform_slug()}"
    for candidate in _cartool_candidates(source_dir, build_dir):
        if _is_usable_cartool(candidate):
            _cartool_path = candidate
            return candidate

    if is_frozen():
        raise OperatorDeviceError(
            "The bundled Operator helper (`cartool`) is missing or incompatible with this build. "
            "Set `OPSDK_CARTOOL` to a working cartool binary for this platform."
        )

    built = _build_cartool(source_dir, build_dir)
    _cartool_path = built
    return built


def _error_message(stderr: bytes, stdout: bytes, exit_code: int) -> str:
    text = (stderr or stdout).decode("utf-8", errors="replace").replace("\r", "\n")
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    return lines[-1] if lines else f"cartool exited with status {exit_code}"


def _run_cartool(
    arguments: list[str],
    timeout: float = 300.0,
    progress_callback: Callable[[int], None] | None = None,
) -> str:
    cartool = find_cartool()
    command = [str(cartool), *arguments]

    if progress_callback is None:
        try:
            result = subprocess.run(command, capture_output=True, timeout=timeout, check=False)
        except subprocess.TimeoutExpired as error:
            raise OperatorDeviceError(f"Operator command timed out after {timeout:.0f} seconds.") from error
        except OSError as error:
            raise OperatorDeviceError(f"Could not run `{cartool}`: {error}") from error

        if result.returncode != 0:
            raise OperatorDeviceError(_error_message(result.stderr, result.stdout, result.returncode))
        return result.stdout.decode("utf-8", errors="replace")

    try:
        process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, bufsize=0)
    except OSError as error:
        raise OperatorDeviceError(f"Could not run `{cartool}`: {error}") from error

    stdout_chunks: list[bytes] = []
    stderr_chunks: list[bytes] = []
    last_percent = [-1]

    def drain_stdout() -> None:
        assert process.stdout is not None
        while True:
            chunk = process.stdout.read(4096)
            if not chunk:
                break
            stdout_chunks.append(chunk)

    def drain_stderr() -> None:
        assert process.stderr is not None
        text = ""
        while True:
            chunk = process.stderr.read(4096)
            if not chunk:
                break
            stderr_chunks.append(chunk)
            text += chunk.decode("utf-8", errors="replace")
            matches = re.findall(r"\((\d+)%\)", text)
            if matches:
                percent = int(matches[-1])
                if percent != last_percent[0]:
                    last_percent[0] = percent
                    try:
                        progress_callback(percent)
                    except Exception:
                        pass

    stdout_thread = threading.Thread(target=drain_stdout, daemon=True)
    stderr_thread = threading.Thread(target=drain_stderr, daemon=True)
    stdout_thread.start()
    stderr_thread.start()

    timed_out = False
    try:
        process.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
        timed_out = True
        process.kill()
        process.wait()
    stdout_thread.join(timeout=5)
    stderr_thread.join(timeout=5)

    if timed_out:
        raise OperatorDeviceError(f"Operator command timed out after {timeout:.0f} seconds.")

    stdout_data = b"".join(stdout_chunks)
    stderr_data = b"".join(stderr_chunks)
    if process.returncode != 0:
        raise OperatorDeviceError(_error_message(stderr_data, stdout_data, process.returncode))
    return stdout_data.decode("utf-8", errors="replace")


def _port_arguments(port: str | None, arguments: list[str]) -> list[str]:
    selected_port = port or os.environ.get("OPSDK_PORT")
    if selected_port:
        arguments.append(selected_port)
    return arguments


def get_operator_status(port: str | None = None) -> dict[str, Any]:
    """Return the device and cartridge information reported by `cartool info --json`."""
    output = _run_cartool(_port_arguments(port, ["info", "--json"]), timeout=30.0)
    try:
        status = json.loads(output)
    except json.JSONDecodeError as error:
        raise OperatorDeviceError("Received an invalid response from the Operator helper.") from error
    if not isinstance(status, dict) or "device" not in status:
        raise OperatorDeviceError("Received an invalid response from the Operator helper.")
    return status


def _require_cartridge(status: dict[str, Any]) -> dict[str, Any]:
    cartridge = status.get("cartridge")
    if not isinstance(cartridge, dict) or not cartridge.get("header_valid"):
        raise OperatorDeviceError("No readable cartridge found in the Operator. Insert a cartridge and reseat it.")
    return cartridge


def _require_operation(status: dict[str, Any], operation: str, description: str) -> None:
    operations = status.get("device", {}).get("ops", {})
    if not operations.get(operation, False):
        raise OperatorDeviceError(f"This firmware/cartridge does not support {description}.")


def _file_sha1(path: Path) -> str:
    digest = hashlib.sha1()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _find_matching_rom(dumped_rom: ROM) -> ROM | None:
    for rom in list_available_roms():
        if (
            rom.game_code == dumped_rom.game_code
            and rom.language == dumped_rom.language
            and rom.revision == dumped_rom.revision
        ):
            return rom
    return None


def _install_rom(dumped_rom_path: Path, dumped_rom: ROM) -> tuple[ROM, Path | None]:
    """Copy a dumped ROM into `roms/`, unless an equivalent supported ROM is already there."""
    existing = _find_matching_rom(dumped_rom) if ROMS_DIRECTORY.is_dir() else None
    if existing is not None:
        return existing, None

    safe_title = re.sub(r"[^A-Za-z0-9._ -]", "_", dumped_rom.game_title.strip()) or "pokemon"
    stem = f"{safe_title} ({dumped_rom.id})"
    destination = ROMS_DIRECTORY / f"{stem}.gba"
    suffix = 2
    while destination.exists():
        if _file_sha1(destination) == _file_sha1(dumped_rom_path):
            return load_rom_data(destination), None
        destination = ROMS_DIRECTORY / f"{stem} ({suffix}).gba"
        suffix += 1

    ROMS_DIRECTORY.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(dumped_rom_path, destination)
    return load_rom_data(destination), destination


def import_profile_from_operator(
    profile_name: str,
    port: str | None = None,
    progress_callback: Callable[[str, int | None], None] | None = None,
) -> Profile:
    """Dump the ROM and save from the cartridge in the Operator and create a new profile from them.

    ``progress_callback`` is called with a status message and an optional percentage (0-100).
    A percentage of ``None`` means the current stage has no measurable progress.
    """
    if not profile_name or not PROFILE_NAME_PATTERN.match(profile_name):
        raise OperatorDeviceError(
            "Profile names can only contain letters, numbers, spaces, underscores and hyphens."
        )
    if profile_name.startswith("_"):
        raise OperatorDeviceError('Profile names cannot start with the underscore "_" character.')
    if profile_directory_exists(profile_name):
        raise OperatorDeviceError(f'A profile named "{profile_name}" already exists.')

    def report(stage: str, percent: int | None = None) -> None:
        if progress_callback is not None:
            progress_callback(stage, percent)

    report("Checking Operator cartridge...")
    status = get_operator_status(port)
    cartridge = _require_cartridge(status)
    if cartridge.get("platform") != "GBA":
        platform_name = cartridge.get("platform_name") or cartridge.get("platform") or "unknown"
        raise OperatorDeviceError(
            f"PokéBot only supports Game Boy Advance (Gen 3) cartridges; detected {platform_name}."
        )
    _require_operation(status, "rom_read", "reading ROMs")
    _require_operation(status, "save_read", "reading save files")

    save_size = int(cartridge.get("save_size", 0))
    if save_size <= 0:
        raise OperatorDeviceError("This cartridge has no save data to import.")

    created_rom_path: Path | None = None
    try:
        with tempfile.TemporaryDirectory(prefix="pokebot-operator-") as temporary_directory:
            temp_dir = Path(temporary_directory)
            dumped_rom_path = temp_dir / "cartridge.gba"
            dumped_save_path = temp_dir / "cartridge.sav"

            report("Dumping ROM from cartridge...", 0)
            rom_progress = (
                (lambda percent: progress_callback("Dumping ROM from cartridge...", percent))
                if progress_callback is not None
                else None
            )
            _run_cartool(_port_arguments(port, ["rom", str(dumped_rom_path)]), progress_callback=rom_progress)
            try:
                dumped_rom = load_rom_data(dumped_rom_path)
            except InvalidROMError as error:
                raise OperatorDeviceError(
                    "The ROM on the cartridge is not a supported Pokémon Gen 3 ROM. "
                    "Only original Ruby, Sapphire, Emerald, FireRed and LeafGreen ROMs are supported. "
                    f"({error})"
                ) from error
            if not dumped_rom.is_gen3:
                raise OperatorDeviceError("The ROM on the cartridge is not a supported Pokémon Gen 3 ROM.")

            report("Dumping save from cartridge...")
            _run_cartool(_port_arguments(port, ["save", str(dumped_save_path)]))
            save_data = dumped_save_path.read_bytes()
            if len(save_data) != save_size:
                raise OperatorDeviceError(
                    f"Save size mismatch: expected {save_size} bytes, read {len(save_data)} bytes."
                )

            report("Creating profile...")
            rom, created_rom_path = _install_rom(dumped_rom_path, dumped_rom)
            try:
                profile = create_profile(profile_name, rom)
            except Exception as error:
                raise OperatorDeviceError(str(error)) from error

            try:
                (profile.path / "current_save.sav").write_bytes(save_data)
                saves_directory = profile.path / "saves"
                saves_directory.mkdir(exist_ok=True)
                backup_path = saves_directory / f"{time.strftime('%Y-%m-%d_%H-%M-%S')}_operator_import.sav"
                backup_path.write_bytes(save_data)
            except BaseException:
                shutil.rmtree(profile.path, ignore_errors=True)
                raise
    except BaseException:
        if created_rom_path is not None:
            created_rom_path.unlink(missing_ok=True)
        raise

    return profile


def download_save_from_operator(port: str | None = None) -> bytes:
    """Read the save file from the cartridge currently in the Operator and return its bytes."""
    status = get_operator_status(port)
    cartridge = _require_cartridge(status)
    if cartridge.get("platform") != "GBA":
        platform_name = cartridge.get("platform_name") or cartridge.get("platform") or "unknown"
        raise OperatorDeviceError(
            f"PokéBot only supports Game Boy Advance (Gen 3) cartridges; detected {platform_name}."
        )
    _require_operation(status, "save_read", "reading save files")

    save_size = int(cartridge.get("save_size", 0))
    if save_size <= 0:
        raise OperatorDeviceError("This cartridge has no save data to download.")

    with tempfile.TemporaryDirectory(prefix="pokebot-operator-") as temporary_directory:
        download_path = Path(temporary_directory) / "download.sav"
        _run_cartool(_port_arguments(port, ["save", str(download_path)]))
        save_data = download_path.read_bytes()

    if len(save_data) != save_size:
        raise OperatorDeviceError(
            f"Save size mismatch: expected {save_size} bytes, downloaded {len(save_data)} bytes."
        )
    return save_data


def upload_save_to_operator(
    save_data: bytes,
    port: str | None = None,
    progress_callback: Callable[[int], None] | None = None,
) -> dict[str, Any]:
    """Write a GBA save file to the cartridge currently in the Operator, verifying it on read-back.

    ``progress_callback`` is called with a percentage (0-100) while the save is being written.
    """
    if not save_data:
        raise OperatorDeviceError("There is no save data in the emulator to upload.")

    status = get_operator_status(port)
    cartridge = _require_cartridge(status)
    if cartridge.get("platform") != "GBA":
        platform_name = cartridge.get("platform_name") or cartridge.get("platform") or "unknown"
        raise OperatorDeviceError(
            f"PokéBot only supports Game Boy Advance (Gen 3) cartridges; detected {platform_name}."
        )
    _require_operation(status, "save_write", "writing save files")
    if cartridge.get("flashcart") or cartridge.get("counterfeit"):
        raise OperatorDeviceError("Writes are refused on this cartridge (flagged as flashcart or counterfeit).")

    expected_size = int(cartridge.get("save_size", 0))
    if expected_size <= 0:
        raise OperatorDeviceError("This cartridge has no save chip to write to.")
    if len(save_data) != expected_size:
        raise OperatorDeviceError(
            f"Save size mismatch: the emulator's save is {len(save_data)} bytes, "
            f"but the cartridge expects {expected_size} bytes."
        )

    with tempfile.TemporaryDirectory(prefix="pokebot-operator-") as temporary_directory:
        upload_path = Path(temporary_directory) / "upload.sav"
        upload_path.write_bytes(save_data)
        _run_cartool(
            _port_arguments(port, ["write-save", str(upload_path)]),
            progress_callback=progress_callback,
        )

    return cartridge

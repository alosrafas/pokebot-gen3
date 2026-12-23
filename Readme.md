# PokéBot Gen3 (libmgba)
[![Wiki](wiki/images/badge_wiki.svg)](wiki/Readme.md) [![Python 3.14](wiki/images/badge_python.svg)](https://www.python.org/downloads/release/python-3149/) [![Code Formatting](wiki/images/badge_black.svg)](https://github.com/psf/black)

[![Discord](wiki/images/badge_discord.svg)](https://discord.com/invite/UtxR3cazUa) [![YouTube](wiki/images/badge_youtube.svg)](https://www.youtube.com/@40_Cakes/streams)

**PokéBot Gen3** is a shiny hunting bot, written in Python that runs `libmgba` + mGBA Python bindings under the hood. Pokémon Ruby, Sapphire, Emerald, FireRed and LeafGreen are supported.

> **Modification notice:** This repository is a modified version of [PokéBot Gen3 by 40Cakes](https://github.com/40Cakes/pokebot-gen3), with Epilogue Operator support added on 2026-12-22. It is distributed under the GNU GPL v3.0 (`LICENSE`); see [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) for credits and third-party licences.

Initially created to complete a Prof. Oak and Living ✨Shiny✨ Dex Challenge in Pokémon Emerald, a 24/7 livestream of the challenge can be found ongoing [here](https://www.youtube.com/watch?v=aQWyyI7JmTk).

[![🔴24/7✨Shiny✨Hunting Bot](https://img.youtube.com/vi/aQWyyI7JmTk/0.jpg)](https://www.youtube.com/watch?v=aQWyyI7JmTk)

# ❓ Getting Started

Visit the [wiki](wiki/Readme.md) for information:
- ❓ [Getting Started](wiki/pages/Getting%20Started.md)
- 🎮 [Emulator Input Mapping](wiki/pages/Configuration%20-%20Key%20Mappings.md)
- 🔎 [Pokémon by Bot Mode](wiki/pages/Pokemon%20By%20Bot%20Mode.md)

# 🔌 Epilogue Operator Integration

PokéBot can talk to an **Epilogue Operator** cartridge reader/writer through the upstream [Operator SDK](https://github.com/epilogue-co/operator-sdk-c) ([documentation](https://preview.epilogue.co/developers/sdk/c)). This lets you use a real Game Boy Advance cartridge as the source and destination for your profile's ROM and save file.

**Requirements**
- An Epilogue GB Operator with firmware **10.1.0 or newer**, or an SN Operator with firmware **1.1.0 or newer** (firmware must include the SDK commands).
- Only **Game Boy Advance (Gen 3)** cartridges are supported: original Pokémon Ruby, Sapphire, Emerald, FireRed and LeafGreen ROMs, with a 128 KiB save.
- Writes are refused on cartridges flagged as flashcarts or counterfeit.
- Use with cartridges you own.

**Features**
- **Import a profile from a cartridge** — In the profile creation screen, enter a profile name and click **Import ROM & Save from Operator**. PokéBot dumps the ROM and save from the cartridge, validates the ROM, creates the profile, and starts it. If no compatible ROM is in `roms/` yet, it is added automatically. On the "no ROMs found" screen there is also an **Import from Operator** button.
  - The original device save is kept at `profiles/<profile>/saves/<timestamp>_operator_import.sav`.
  - Profiles created from an Operator start from the cartridge save; there is no save state, so continue from the in-game menu.
- **Download the cartridge save into the bot** — **Emulator → Download Save from Operator Cartridge** reads the save from the cartridge, asks for confirmation, replaces the emulator's save with it, and restarts the emulator. Use this after playing on a real GBA/cartridge and wanting the bot to pick up that progress.
  - Before replacing anything, the old save is backed up to `profiles/<profile>/saves/<timestamp>_before_operator_download.sav` and the old state to `profiles/<profile>/states/<timestamp>_before_operator_download.ss1`.
  - Unsaved progress in the current emulator session is discarded, so save in-game first if you need it.
- **Upload the emulator save back to the cartridge** — **Emulator → Upload Save to Operator Cartridge** writes the emulator's current save to the cartridge after confirmation. Save your progress **in-game** first. The upload runs in the background, shows progress, and verifies the written save by reading it back from the cartridge.

## Building the Operator helper (`cartool`)

All hardware access goes through the `cartool` command-line helper in `tools/cartool/`. It is built against the upstream [epilogue-co/operator-sdk-c](https://github.com/epilogue-co/operator-sdk-c) repository, which CMake fetches automatically during the first build (pinned to a known-compatible revision in `tools/cartool/CMakeLists.txt`). **You normally do not need to build it manually:** on the first Operator action, PokéBot checks whether a compatible `cartool` for the current OS/architecture exists (by running `cartool --version`) and, if not, builds one automatically with CMake.

- Automatic builds are placed in `build/pokebot-<os>-<arch>/` (for example `pokebot-darwin-arm64` or `pokebot-linux-x86_64`). The upstream SDK checkout is stored inside that build folder, so it is cached after the first build.
- Compatible manual builds at `tools/cartool/build/cartool` are also detected and reused.
- Auto-building requires **CMake** on `PATH`, **Git** (to fetch the upstream SDK on the first build) and a C99 compiler:
  - macOS: Xcode Command Line Tools (`xcode-select --install`, which includes Git) plus CMake
  - Linux: `build-essential` (or equivalent), `git` plus CMake
  - Windows: MSVC Build Tools or MinGW, Git plus CMake

Manual build:

```sh
cd tools/cartool
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build
```

The resulting helper is at `tools/cartool/build/cartool` (or `build/Release/cartool.exe` with multi-config generators). To build against a local Operator SDK checkout instead of fetching it from GitHub, pass `-DOPSDK_DIR=/path/to/operator-sdk-c` at configure time (or set the `OPSDK_DIR` environment variable when using PokéBot's automatic build).

Useful `cartool` commands:

```sh
cartool --version                    # helper/API compatibility version
cartool info [--json] [PORT]         # show Operator and cartridge info
cartool rom OUTPUT.rom [PORT]        # dump the cartridge ROM
cartool save OUTPUT.sav [PORT]       # dump the cartridge save
cartool write-save INPUT.sav [PORT]  # write and verify a save on the cartridge
cartool rtc [PORT]                   # read the cartridge RTC
```

Environment overrides:
- `OPSDK_CARTOOL=/path/to/cartool` — force a specific helper binary. It must report a compatible `cartool --version`.
- `OPSDK_PORT=/dev/...` — use a specific serial port instead of auto-detecting the Operator.
- `OPSDK_DIR=/path/to/operator-sdk-c` — build against a local Operator SDK source checkout instead of fetching the pinned upstream revision.

# 🐧 Linux AppImages (arm64 & x86_64)

Self-contained **Linux AppImages** can be built and run without installing Python, mGBA bindings, Tk, audio libraries, or the Operator helper on the target machine. Both **arm64 (aarch64)** and **x86_64** are supported.

**Running an AppImage**

```sh
chmod +x Pokebot-Gen3-<version>-linux-<arch>.AppImage
./Pokebot-Gen3-<version>-linux-<arch>.AppImage
```

Replace `<arch>` with `arm64` or `x86_64`.

- Built on Debian 12 (glibc 2.36) for broad Linux compatibility; requires an `<arch>` Linux desktop with X11 or Wayland/XWayland (x86_64 or aarch64).
- Includes Tk/Tcl, X11 libraries, fonts/fontconfig, PortAudio/ALSA, mGBA/libmgba-py, and a prebuilt native `cartool` helper, so the Operator features work without CMake, Git, a compiler, or network access on the target machine.
- User data is stored in `$XDG_DATA_HOME/pokebot-gen3` (usually `~/.local/share/pokebot-gen3`), with `profiles/`, `roms/`, and `plugins/` directories created automatically. Override with `POKEBOT_DATA_DIR=/path/to/data`.
- If your system does not have FUSE (`libfuse2`), run it with:
  ```sh
  ./Pokebot-Gen3-<version>-linux-<arch>.AppImage --appimage-extract-and-run
  ```
  or extract it with `--appimage-extract` and launch `squashfs-root/AppRun`.

**Building the AppImages**

The build runs in an architecture-specific Docker container (works with Colima/Docker Desktop on macOS or Docker on Linux):

```sh
# Make sure Docker/Colima is running, e.g. `colima start`
./packaging/linux-appimage/build.sh arm64
./packaging/linux-appimage/build.sh x86_64
```

The resulting files are placed in `dist/Pokebot-Gen3-<version>-linux-arm64.AppImage` and `dist/Pokebot-Gen3-<version>-linux-x86_64.AppImage`. The build caches the Debian builder image, mGBA/libmgba-py and Python virtualenv under `build/linux-<arch>/`. Optional environment variables: `POKEBOT_BUILD_IMAGE` (default `pokebot-linux-<arch>-builder:bookworm`), `POKEBOT_VERSION`, `POKEBOT_BUILD_JOBS`, and `REBUILD_IMAGE=1` to rebuild the builder image.

Building x86_64 on an Apple Silicon Mac works through Colima's QEMU emulation (slower on the first build, then cached). Building on a native x86_64 Linux/Windows/WSL Docker host is faster but produces the same Debian 12-based AppImage.

# 🍎 macOS App

A native macOS **`Pokebot-Gen3.app`** bundle can be built and run without installing Python, mGBA bindings, Tk, audio libraries, CMake, or the Operator helper on the target Mac. The build script native-compiles for the current Mac architecture (`arm64` on Apple Silicon, `x86_64` on Intel Macs).

**Running the app**

- Open `dist/Pokebot-Gen3.app`, or install it from the generated DMG/ZIP (`Pokebot-Gen3-<version>-macos-<arch>.dmg` / `.zip`) by dragging the app to Applications.
- The app is **ad-hoc signed, not Developer ID signed or notarized**. On another Mac, if Gatekeeper blocks a downloaded copy, right-click the app → **Open**, or clear the quarantine flag:
  ```sh
  xattr -dr com.apple.quarantine /Applications/Pokebot-Gen3.app
  ```
  For warning-free distribution, sign with an Apple Developer ID and notarize it.
- Bundled pieces: Python runtime and dependencies, mGBA/libmgba-py, Tcl/Tk, PortAudio, and a native arm64/x86_64 `cartool` Operator helper. Operator features work without CMake, Git, a compiler, Homebrew, or network access on the target Mac.
- User data is stored in `~/Library/Application Support/PokebotGen3` (`profiles/`, `roms/`, `plugins/` are created automatically). Override with `POKEBOT_DATA_DIR=/path/to/data`.
- For CLI/headless use, run the inner executable:
  ```sh
  ./Pokebot-Gen3.app/Contents/MacOS/Pokebot-Gen3 --help
  ./Pokebot-Gen3.app/Contents/MacOS/Pokebot-Gen3 --headless --no-audio <profile>
  ```

**Building the app**

```sh
# On the Mac architecture you want to build for:
./packaging/macos/build.sh
```

Requires macOS with Xcode Command Line Tools, CMake (`brew install cmake`), Git, and a supported Python 3.11–3.15 (override with `POKEBOT_PYTHON=/path/to/python` if needed). The first build downloads/built mGBA/libmgba-py and Python packages, then caches them under `build/macos-<arch>/`.

Outputs in `dist/`:
- `Pokebot-Gen3.app`
- `Pokebot-Gen3-<version>-macos-<arch>.zip`
- `Pokebot-Gen3-<version>-macos-<arch>.dmg`

PyInstaller cannot cross-compile macOS architectures: run the script on an Apple Silicon Mac for `macos-arm64`, or on an Intel Mac for `macos-x86_64` (the script also detects the current architecture automatically).

# 🪟 Windows Portable ZIP (x64)

A portable Windows release is built as a ZIP containing `Pokebot-Gen3\Pokebot-Gen3.exe` and its `_internal\` files. It opens a **console window with logs alongside the GUI**, and requires no Python, CMake, Git, WSL, or Operator SDK installation on the target PC.

**Running the Windows build**

1. Download `Pokebot-Gen3-<version>-windows-x64.zip` (from a build artifact/release).
2. Unzip it and run:
   ```text
   Pokebot-Gen3\Pokebot-Gen3.exe
   ```
3. A console window opens with the bot log output and the Tk GUI opens as well.
4. User data is stored in `%LOCALAPPDATA%\PokebotGen3` (`profiles\`, `roms\`, `plugins\` are created automatically). Override with `POKEBOT_DATA_DIR=C:\path\to\data`.

- Bundled pieces: Python 3.13 x64, Python dependencies (`pywin32`, Pillow, sounddevice/PortAudio DLLs, etc.), Tcl/Tk, mGBA/libmgba-py Windows DLLs, and a prebuilt x64 `cartool.exe` Operator helper.
- The executable is unsigned, so Windows SmartScreen may show “Windows protected your PC” → **More info → Run anyway**. A code-signing certificate is needed to remove that warning.

**Building the Windows ZIP**

No Windows machine is required: use the **Build Windows release** GitHub Actions workflow (`.github/workflows/build-windows-release.yml`):

- Go to the repo’s **Actions** tab → **Build Windows release** → **Run workflow** (optionally enter a version).
- It runs on `windows-latest`, builds `cartool.exe` with CMake/MSVC, downloads the official Windows mGBA bindings, runs PyInstaller and uploads the ZIP artifact `Pokebot-Gen3-windows-x64`.
- Pushing a tag also triggers the workflow; the tag name is used as the version.

Alternatively, on an x64 Windows PC with Python 3.11–3.15, CMake, Git and Visual Studio Build Tools (MSVC) installed:

```powershell
powershell -ExecutionPolicy Bypass -File packaging\windows\build.ps1
# optional:
powershell -ExecutionPolicy Bypass -File packaging\windows\build.ps1 -Version 1.0.0 -Python C:\Path\python.exe
```

The result is written to `dist\Pokebot-Gen3-<version>-windows-x64.zip`. PyInstaller cannot cross-compile Windows executables from macOS/Linux, so use GitHub Actions or a Windows machine.

# ✨ Preamble

You are welcome to use or stream the bot in any way you want, including streaming your own 24/7 Prof. Oak challenge streams.

The intent of this bot is not to _cheat_ for shinies or complete the game as fast as possible, but instead to transform generation 3 Pokémon games into somewhat of an idle game, stacking up millions of encounters searching for that one encounter, or completing an absurd challenge.

The bot is frame perfect and can _technically_ cheat by reading data from any point in memory and manipulating RNG. By default, it will attempt to perform actions as if a human were playing to make gameplay as representative as possible, some examples:
- Starter Pokémon are generated just _1 frame_ after confirming the starter selection, the bot will wait until the battle begins, and the starter Pokémon sprite is visible before soft resetting
- It's possible to peek inside un-hatched eggs to view stats and shininess as soon as they're received from the daycare, the bot will wait until the eggs are fully hatched before checking and logging
- Feebas tile locations _could_ be instantly located by reading memory, instead, the bot will attempt to locate the tiles by searching each tile individually

# 😎 Showcase

|              Main interface              |              Load save state              |              Debug mode              |
|:----------------------------------------:|:-----------------------------------------:|:------------------------------------:|
| ![image](wiki/images/main_interface.png) | ![image](wiki/images/load_save_state.png) | ![image](wiki/images/debug_mode.png) |

| Shiny encounter GIFs            | 
|---------------------------------|
| ![image](wiki/images/shiny.gif) |

|             Discord shiny notifications              |              Discord phase stats              |              Discord milestones              |
|:----------------------------------------------------:|:---------------------------------------------:|:--------------------------------------------:|
| ![image](wiki/images/discord_shiny_notification.png) | ![image](wiki/images/discord_phase_stats.png) | ![image](wiki/images/discord_milestones.png) |

| Automatically saves PKHeX .pk3 file | HTTP API                           |
|-------------------------------------|------------------------------------|
| ![image](wiki/images/pk3_files.png) | ![image](wiki/images/http_api.png) |

# ❤ Attributions

Original project:

- [PokéBot Gen3](https://github.com/40Cakes/pokebot-gen3) by 40Cakes (GPL-3.0). This repository is a modified derivative; see [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) for the modification note and full third-party credits.

Core functionality:

- [mGBA](https://github.com/mgba-emu/mgba)
- [libmgba-py](https://github.com/hanzi/libmgba-py/)
- [Epilogue Operator SDK](https://github.com/epilogue-co/operator-sdk-c) ([documentation](https://preview.epilogue.co/developers/sdk/c)) — used by `tools/cartool/` under the Epilogue Operator SDK License (`tools/cartool/LICENSE.operator-sdk`). Epilogue and Operator are trademarks of Parametric Semiconductors S.R.L.; this project is not affiliated with or endorsed by Epilogue.

Other awesome PokéBot projects:

- [PokéBot NDS](https://github.com/wyanido/pokebot-nds/)

Decompiled symbol tables and other various data from the following projects:

- [Pokémon Emerald decompilation](https://github.com/pret/pokeemerald) ([symbols](https://github.com/pret/pokeemerald/tree/symbols))
- [Pokémon Ruby and Sapphire decompilation](https://github.com/pret/pokeruby) ([symbols](https://github.com/pret/pokeruby/tree/symbols))
- [Pokémon FireRed and LeafGreen decompilation](https://github.com/pret/pokefirered) ([symbols](https://github.com/pret/pokefirered/tree/symbols))

Test save states and bot profiles:

- [Johnnie's PokéBot-Profiles](https://github.com/johnnieb333/Pokebot-Profiles)

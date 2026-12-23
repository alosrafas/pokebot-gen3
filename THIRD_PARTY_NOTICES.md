# Third-Party Notices and Credits

This project is a modified version of **PokéBot Gen3** by 40Cakes:
https://github.com/40Cakes/pokebot-gen3

The original project is licensed under the GNU General Public License v3.0 (`LICENSE`).
This repository contains modifications adding Epilogue Operator integration (2026-12-22),
including the Operator helper in `tools/cartool/`, profile import/download/upload actions,
and the associated Python modules.

## Epilogue Operator SDK

`tools/cartool/` is built against the upstream Epilogue Operator SDK:
https://github.com/epilogue-co/operator-sdk-c

- SDK documentation: https://preview.epilogue.co/developers/sdk/c
- The SDK is fetched automatically at build time and is not vendored in this repository.
- `tools/cartool/portable.h` is derived from the Operator SDK examples and is distributed
  under the **Epilogue Operator SDK License** (full text in `tools/cartool/LICENSE.operator-sdk`).
- Epilogue and Operator are names/trademarks of Parametric Semiconductors S.R.L. This project
  is compatible with Operator devices but is not affiliated with, sponsored, certified or
  endorsed by Epilogue.
- Operator-device functionality in this project is not gated behind any payment, subscription
  or paid upgrade.

## mGBA / libmgba-py

- mGBA: https://github.com/mgba-emu/mgba (Mozilla Public License 2.0)
- libmgba-py: https://github.com/hanzi/libmgba-py/

The `mgba/` bindings are downloaded at runtime by the bot's dependency setup and are not
checked into this repository.

## Linux AppImage build

The Linux arm64 AppImage bundles mGBA/libmgba-py, the Epilogue Operator SDK helper
(`cartool`), Python runtime dependencies, and runtime libraries from Debian 12
(Tcl/Tk, X11, fontconfig/freetype, DejaVu fonts, ALSA/PortAudio, etc.). Their
licence notices are included in the AppImage under
`usr/share/doc/pokebot-third-party/`.

## macOS app build

The macOS `.app` bundle includes mGBA/libmgba-py, the Epilogue Operator SDK helper
(`cartool`), Python runtime dependencies, Tcl/Tk, and PortAudio (from
`_sounddevice_data`). Their respective licence notices are bundled with their
packages and in this notice file. The app is ad-hoc signed only and is not notarized
by Apple.

## Windows build

The Windows portable ZIP includes the official `libmgba-py` win64 bindings
(mGBA/libmgba-py and their bundled runtime DLLs), the Epilogue Operator SDK helper
(`cartool.exe`), Python runtime dependencies, `pywin32`, PortAudio DLLs from
`_sounddevice_data`, and Tcl/Tk. Their respective licence notices are bundled with
their packages and in this notice file.

## Data and test assets

- Decompiled symbol tables and related data come from the pret decompilation projects:
  - https://github.com/pret/pokeemerald
  - https://github.com/pret/pokeruby
  - https://github.com/pret/pokefirered
- Test save states in `tests/states/` are upstream PokéBot test fixtures.
- Pokémon and related names are trademarks of their respective owners. This project contains
  no ROM files, and ROMs/saves used with the bot are supplied by the user from cartridges or
  files they own.

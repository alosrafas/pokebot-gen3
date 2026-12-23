param(
    [string]$Version = "",
    [string]$Python = ""
)

$ErrorActionPreference = "Stop"

$Root = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$Work = Join-Path $Root "build\windows"
$Stage = Join-Path $Work "stage"
$Venv = Join-Path $Work "venv"
$DistDir = Join-Path $Root "dist"

if (-not [Environment]::Is64BitOperatingSystem) {
    throw "A 64-bit Windows installation is required."
}

if (-not $Version) {
    try {
        $Version = (& git -C $Root describe --tags --always --dirty 2>$null).Trim()
    } catch {
        $Version = ""
    }
    if (-not $Version) {
        $Version = "dev"
    }
}

Write-Host "==> Building Windows x64 release $Version"

foreach ($tool in @("cmake", "git")) {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
        throw "Required tool '$tool' was not found in PATH."
    }
}

New-Item -ItemType Directory -Force -Path $Work, $DistDir | Out-Null

# ---------------------------------------------------------------------------
# Python virtualenv with project requirements + PyInstaller
# ---------------------------------------------------------------------------
$PythonExe = $null
$PythonArgs = @()
if ($Python) {
    $PythonExe = $Python
} else {
    $candidates = @(
        @{ Exe = "python"; Args = @() },
        @{ Exe = "py"; Args = @("-3.13") },
        @{ Exe = "py"; Args = @("-3.14") },
        @{ Exe = "py"; Args = @("-3.12") },
        @{ Exe = "py"; Args = @("-3.11") }
    )
    foreach ($candidate in $candidates) {
        if (-not (Get-Command $candidate.Exe -ErrorAction SilentlyContinue)) {
            continue
        }
        $candidateArgs = $candidate.Args
        & $candidate.Exe @candidateArgs -c "import sys; raise SystemExit(0 if (3, 11) <= sys.version_info[:2] <= (3, 15) else 1)" 2>$null
        if ($LASTEXITCODE -eq 0) {
            $PythonExe = $candidate.Exe
            $PythonArgs = $candidate.Args
            break
        }
    }
}
if (-not $PythonExe) {
    throw "No supported Python (3.11-3.15) found. Pass -Python <path-to-python.exe>."
}

if (-not (Test-Path (Join-Path $Venv "Scripts\python.exe"))) {
    Write-Host "==> Creating build virtualenv"
    & $PythonExe @PythonArgs -m venv $Venv
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to create virtualenv."
    }
}

$VenvPython = Join-Path $Venv "Scripts\python.exe"
$VenvPyInstaller = Join-Path $Venv "Scripts\pyinstaller.exe"

if (-not (Test-Path (Join-Path $Venv ".pokebot-installed"))) {
    Write-Host "==> Installing Python requirements and PyInstaller"
    & $VenvPython -m pip install --disable-pip-version-check -q --upgrade pip wheel setuptools
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to upgrade pip/setuptools."
    }

    $oldPythonPath = $env:PYTHONPATH
    $env:PYTHONPATH = $Root
    $requirementsScript = @"
import requirements

for module in requirements.required_modules:
    print(module)
"@
    $requirements = $requirementsScript | & $VenvPython -
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to read requirements.py."
    }
    if ($null -eq $oldPythonPath) {
        Remove-Item Env:PYTHONPATH -ErrorAction SilentlyContinue
    } else {
        $env:PYTHONPATH = $oldPythonPath
    }

    $requirementsPath = Join-Path $Work "requirements.txt"
    $requirements | Set-Content -Encoding ASCII $requirementsPath
    & $VenvPython -m pip install --disable-pip-version-check -q `
        -r $requirementsPath "pyinstaller>=6,<7"
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to install Python requirements."
    }
    New-Item -ItemType File -Force (Join-Path $Venv ".pokebot-installed") | Out-Null
}

# ---------------------------------------------------------------------------
# mGBA Windows bindings (official libmgba-py win64 archive)
# ---------------------------------------------------------------------------
$MgbaZip = Join-Path $Work "libmgba-py_0.2.0_win64.zip"
$MgbaExtract = Join-Path $Work "mgba-win64"
if (-not (Test-Path (Join-Path $MgbaExtract "mgba\_pylib.pyd"))) {
    if (-not (Test-Path $MgbaZip)) {
        Write-Host "==> Downloading libmgba-py Windows bindings"
        Invoke-WebRequest -Uri "https://github.com/hanzi/libmgba-py/releases/download/0.2.0-2/libmgba-py_0.2.0_win64.zip" -OutFile $MgbaZip -UseBasicParsing
    }
    if (Test-Path $MgbaExtract) {
        Remove-Item -Recurse -Force $MgbaExtract
    }
    New-Item -ItemType Directory -Force $MgbaExtract | Out-Null
    Expand-Archive -Path $MgbaZip -DestinationPath $MgbaExtract -Force
}
if (-not (Test-Path (Join-Path $MgbaExtract "mgba\_pylib.pyd"))) {
    throw "Downloaded libmgba-py archive did not contain mgba/_pylib.pyd."
}

# ---------------------------------------------------------------------------
# cartool (Operator SDK helper)
# ---------------------------------------------------------------------------
$CartoolBuild = Join-Path $Work "cartool-build"
$CartoolExe = Get-ChildItem -Path $CartoolBuild -Filter "cartool.exe" -Recurse -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -notmatch "CMakeFiles" } |
    Select-Object -First 1
if (-not $CartoolExe) {
    Write-Host "==> Building cartool.exe"
    cmake -S (Join-Path $Root "tools\cartool") -B $CartoolBuild -A x64 -DCMAKE_BUILD_TYPE=Release
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to configure cartool."
    }
    cmake --build $CartoolBuild --config Release --target cartool --parallel
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to build cartool."
    }
    $CartoolExe = Get-ChildItem -Path $CartoolBuild -Filter "cartool.exe" -Recurse |
        Where-Object { $_.FullName -notmatch "CMakeFiles" } |
        Select-Object -First 1
}
if (-not $CartoolExe) {
    throw "cartool.exe was not produced by the build."
}
& $CartoolExe.FullName --version
if ($LASTEXITCODE -ne 0) {
    throw "cartool.exe failed its --version check."
}

# ---------------------------------------------------------------------------
# Prepare staging tree
# ---------------------------------------------------------------------------
Write-Host "==> Preparing staging tree"
if (Test-Path $Stage) {
    Remove-Item -Recurse -Force $Stage
}
$copyScript = @"
import shutil, sys
from pathlib import Path

root = Path(sys.argv[1])
stage = Path(sys.argv[2])
version = sys.argv[3]
top_exclude = {
    ".git", ".github", ".gitattributes", "build", "dist", "mgba", "packaging",
    "plugins", "pokebot", "profiles", "profiles_from_pc", "roms", "tests", "wiki",
}
name_exclude = {"__pycache__"}

def ignore(directory, names):
    current = Path(directory)
    result = set()
    for name in names:
        if name in name_exclude or name.endswith(".pyc"):
            result.add(name)
            continue
        if current == root:
            if name in top_exclude or name.startswith(".last-") or name.endswith(".zip"):
                result.add(name)
    return result

shutil.copytree(root, stage, ignore=ignore)
(stage / "modules" / "version.py").write_text(
    'pokebot_name = "PokéBot Gen3"\npokebot_version = "' + version + '"\n',
    encoding="utf-8",
)
"@
$copyScript | & $VenvPython - $Root $Stage $Version
if ($LASTEXITCODE -ne 0) {
    throw "Failed to prepare staging tree."
}

Remove-Item -Recurse -Force (Join-Path $Stage "mgba") -ErrorAction SilentlyContinue
Copy-Item -Recurse -Force (Join-Path $MgbaExtract "mgba") (Join-Path $Stage "mgba")

New-Item -ItemType Directory -Force (Join-Path $Stage "tools\cartool") | Out-Null
Copy-Item -Force $CartoolExe.FullName (Join-Path $Stage "tools\cartool\cartool.exe")

# ---------------------------------------------------------------------------
# Application icon
# ---------------------------------------------------------------------------
$IconPath = Join-Path $Work "Pokebot.ico"
$iconScript = @"
import sys
from pathlib import Path
from PIL import Image

stage = Path(sys.argv[1])
out = Path(sys.argv[2])
sprite = stage / "modules" / "web" / "static" / "sprites" / "other" / "Birch.png"
image = Image.open(sprite).convert("RGBA")
image.save(out, format="ICO", sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)])
"@
$iconScript | & $VenvPython - $Stage $IconPath
if ($LASTEXITCODE -ne 0) {
    throw "Failed to generate application icon."
}

# ---------------------------------------------------------------------------
# Build with PyInstaller (portable folder, console window enabled)
# ---------------------------------------------------------------------------
Write-Host "==> Running PyInstaller"
$PyInstallerDist = Join-Path $Work "pyinstaller-dist"
$PyInstallerBuild = Join-Path $Work "pyinstaller-build"
if (Test-Path $PyInstallerDist) {
    Remove-Item -Recurse -Force $PyInstallerDist
}
if (Test-Path $PyInstallerBuild) {
    Remove-Item -Recurse -Force $PyInstallerBuild
}
$SpecPath = Join-Path $Stage "pokebot.spec"
if (Test-Path $SpecPath) {
    Remove-Item -Force $SpecPath
}

Push-Location $Stage
try {
    $pyInstallerArgs = @(
        "--noconfirm",
        "--clean",
        "--onedir",
        "--console",
        "--name", "Pokebot-Gen3",
        "--icon", $IconPath,
        "--distpath", $PyInstallerDist,
        "--workpath", $PyInstallerBuild,
        "--paths", $Stage,
        "--collect-submodules", "modules",
        "--hidden-import", "mgba",
        "--hidden-import", "mgba.arm",
        "--hidden-import", "mgba.audio",
        "--hidden-import", "mgba.core",
        "--hidden-import", "mgba.debugger",
        "--hidden-import", "mgba.gamedata",
        "--hidden-import", "mgba.gb",
        "--hidden-import", "mgba.gba",
        "--hidden-import", "mgba.image",
        "--hidden-import", "mgba.log",
        "--hidden-import", "mgba.memory",
        "--hidden-import", "mgba.png",
        "--hidden-import", "mgba.sm83",
        "--hidden-import", "mgba.thread",
        "--hidden-import", "mgba.tile",
        "--hidden-import", "mgba.vfs",
        "--hidden-import", "PIL._tkinter_finder",
        "--hidden-import", "win32api",
        "--hidden-import", "win32com",
        "--hidden-import", "win32com.shell",
        "--hidden-import", "win32com.shell.shell",
        "--hidden-import", "pythoncom",
        "--hidden-import", "pywintypes",
        "--collect-all", "ttkthemes",
        "--collect-all", "plyer",
        "--collect-all", "showinfm",
        "--collect-all", "_sounddevice_data",
        "--add-data", "$Stage\modules\config\templates;modules/config/templates",
        "--add-data", "$Stage\modules\data;modules/data",
        "--add-data", "$Stage\modules\fonts;modules/fonts",
        "--add-data", "$Stage\modules\web\static;modules/web/static",
        "--add-data", "$Stage\mgba;mgba",
        "--add-binary", "$Stage\tools\cartool\cartool.exe;tools/cartool",
        "--add-data", "$Stage\tools\cartool\LICENSE.operator-sdk;tools/cartool",
        "--add-data", "$Stage\LICENSE;.",
        "--add-data", "$Stage\THIRD_PARTY_NOTICES.md;.",
        "--add-data", "$Stage\Readme.md;.",
        "$Stage\pokebot.py"
    )
    & $VenvPyInstaller @pyInstallerArgs
    if ($LASTEXITCODE -ne 0) {
        throw "PyInstaller failed."
    }
} finally {
    Pop-Location
}

$AppDir = Join-Path $PyInstallerDist "Pokebot-Gen3"
$ExePath = Join-Path $AppDir "Pokebot-Gen3.exe"
if (-not (Test-Path $ExePath)) {
    throw "PyInstaller did not produce $ExePath"
}

# Quick smoke test: imports all modules (Tk, mGBA DLLs, sounddevice, etc.) and exits.
$SmokeData = Join-Path $Work "smoke-data"
if (Test-Path $SmokeData) {
    Remove-Item -Recurse -Force $SmokeData
}
$OldDataDir = $env:POKEBOT_DATA_DIR
$env:POKEBOT_DATA_DIR = $SmokeData
& $ExePath --help | Out-Null
$HelpExit = $LASTEXITCODE
if ($null -eq $OldDataDir) {
    Remove-Item Env:POKEBOT_DATA_DIR -ErrorAction SilentlyContinue
} else {
    $env:POKEBOT_DATA_DIR = $OldDataDir
}
if ($HelpExit -ne 0) {
    throw "Smoke test failed: Pokebot-Gen3.exe --help exited with $HelpExit."
}

# ---------------------------------------------------------------------------
# Package portable ZIP
# ---------------------------------------------------------------------------
$ZipPath = Join-Path $DistDir "Pokebot-Gen3-$Version-windows-x64.zip"
if (Test-Path $ZipPath) {
    Remove-Item -Force $ZipPath
}
Write-Host "==> Creating $ZipPath"
Compress-Archive -Path $AppDir -DestinationPath $ZipPath -CompressionLevel Optimal -Force
if ($LASTEXITCODE -ne 0 -and $null -ne $LASTEXITCODE) {
    throw "Failed to create ZIP archive."
}

$Hash = (Get-FileHash -Path $ZipPath -Algorithm SHA256).Hash.ToLower()
Write-Host "==> Done:"
Write-Host "    $ZipPath"
Write-Host "    SHA-256: $Hash"

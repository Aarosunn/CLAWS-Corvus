# Downloads the faster-whisper medium.en checkpoint to models\stt\whisper-medium.en\.
# faster-whisper auto-downloads on first model construction, but doing it here
# means demos don't pause on first launch.

$ErrorActionPreference = 'Stop'

$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$ModelDir = Join-Path $ProjectRoot 'models\stt\whisper-medium.en'

# Refuse to run if the project's .venv looks Linux-shaped — `uv run` would
# recreate the venv with Windows binaries and clobber the Linux install.
# Run this from Linux/WSL bash in that case.
if (Test-Path (Join-Path $ProjectRoot '.venv\bin\python')) {
    [Console]::Error.WriteLine('ERROR: project .venv looks Linux-shaped (./.venv/bin/python exists) but this')
    [Console]::Error.WriteLine('       script is being run from Windows PowerShell. `uv run` would recreate')
    [Console]::Error.WriteLine('       the venv as Windows and wipe the Linux install. Run from Linux/WSL bash.')
    exit 2
}

New-Item -ItemType Directory -Force -Path $ModelDir | Out-Null

$py = @"
from faster_whisper import download_model
path = download_model("medium.en", output_dir=r"$ModelDir")
print(f"Whisper medium.en downloaded to: {path}")
"@

$py | uv run python -

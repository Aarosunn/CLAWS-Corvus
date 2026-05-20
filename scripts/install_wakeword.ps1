# Verifies the wake-word preprocessor + custom keyword ONNX files are present
# in the repo at the paths src/voice/wake_word.py expects.
#
# These are tracked in git (small files), so a fresh `uv sync` already has
# them — this script just confirms nothing was stripped (e.g., by Windows
# Defender, which has done it before to .onnx files inside .venv).

$ErrorActionPreference = 'Stop'

$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path

$Required = @(
    (Join-Path $ProjectRoot 'models\openwakeword\melspectrogram.onnx'),
    (Join-Path $ProjectRoot 'models\openwakeword\embedding_model.onnx'),
    (Join-Path $ProjectRoot 'models\wake_word\hey_corvus.onnx'),
    (Join-Path $ProjectRoot 'models\wake_word\hey_corvus.onnx.data')
)

$missing = 0
foreach ($path in $Required) {
    if (Test-Path $path) {
        Write-Host "  ok: $path"
    } else {
        [Console]::Error.WriteLine("  MISSING: $path")
        $missing++
    }
}

if ($missing -gt 0) {
    [Console]::Error.WriteLine("ERROR: $missing wake-word file(s) missing. Restore from git:")
    [Console]::Error.WriteLine('       git checkout HEAD -- models/openwakeword/ models/wake_word/')
    exit 1
}

Write-Host 'All wake-word files present.'

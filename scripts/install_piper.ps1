# Downloads a Piper voice (en_US-lessac-medium by default) into models\tts\piper\.

param(
    [string]$Voice = 'en_US-lessac-medium'
)

$ErrorActionPreference = 'Stop'

$Target = Join-Path (Resolve-Path (Join-Path $PSScriptRoot '..')).Path 'models\tts\piper'
New-Item -ItemType Directory -Force -Path $Target | Out-Null

$BaseUrl = 'https://huggingface.co/rhasspy/piper-voices/resolve/main/en/en_US/lessac/medium'

$OnnxPath = Join-Path $Target "$Voice.onnx"
$JsonPath = Join-Path $Target "$Voice.onnx.json"

Invoke-WebRequest -Uri "$BaseUrl/$Voice.onnx"      -OutFile $OnnxPath
Invoke-WebRequest -Uri "$BaseUrl/$Voice.onnx.json" -OutFile $JsonPath

Write-Host "Installed Piper voice to: $OnnxPath"

param([ValidateSet('Debug','Release')][string]$Configuration = 'Release', [switch]$Analyze, [switch]$Tests, [switch]$Setup)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'common.ps1')
$msbuild = Get-MSBuildPath
$lockPath = Join-Path $root 'build.lock'
$lock = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
try {
	& $msbuild (Join-Path $root 'DisplayMind.vcxproj') /nologo /verbosity:minimal /m:1 "/p:Configuration=$Configuration" /p:Platform=x64 "/p:Analyze=$($Analyze.IsPresent.ToString().ToLowerInvariant())"
	if ($LASTEXITCODE -ne 0) { throw "Native build failed ($LASTEXITCODE)." }
	if ($Tests) {
		& $msbuild (Join-Path $root 'DisplayMind.Tests.vcxproj') /nologo /verbosity:minimal /m:1 /p:Configuration=Release /p:Platform=x64
		if ($LASTEXITCODE -ne 0) { throw "Native test build failed ($LASTEXITCODE)." }
	}
} finally { $lock.Dispose() }
# -Setup also builds dist\DisplayMind-Setup.exe around the app just built (package.ps1 builds the release one after preflight).
if ($Setup) { Build-Setup -Root $root -ExecutablePath (Join-Path $root 'dist\DisplayMind.exe') | Out-Null }

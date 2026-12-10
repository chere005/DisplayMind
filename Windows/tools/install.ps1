# Installs the packaged, preflight-verified setup program for the current user (silently), the way the in-app updater does.
# The setup program owns the install: it closes and reopens a running DisplayMind, refuses while an apply or recovery is
# active, keeps %LOCALAPPDATA%\DisplayMind untouched and puts the previous files back if anything fails.
param(
	[string]$InstallDirectory,
	[string]$DataDirectory,
	[switch]$Launch,
	[string]$TestRoot  # test-only: install inside this temporary folder instead of the real per-user locations
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'verification.ps1')
$app = Join-Path $root 'dist\DisplayMind.exe'
$reportPath = Join-Path $root 'artifacts\verification.json'
$report = Get-Content -LiteralPath $reportPath -Raw | ConvertFrom-Json
if ($report.testsFailed -ne 0 -or (Get-FileHash -LiteralPath $app -Algorithm SHA256).Hash -ne $report.executableSha256) {
	throw 'The executable has not passed preflight. Run tools/preflight.ps1.'
}
if ((Get-Item -LiteralPath $app).VersionInfo.ProductVersion -ne $report.version) { throw 'Executable and verification versions disagree.' }
$setup = Join-Path $root "dist\DisplayMind-Setup-$($report.version)-x64.exe"
if (-not (Test-Path -LiteralPath $setup)) { throw 'Run tools/package.ps1 first: the setup program has not been built.' }
$published = (Get-Content -LiteralPath "$setup.sha256" -Raw).Trim().Split(' ')[0]
if ((Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash.ToLowerInvariant() -ne $published) { throw 'The setup program does not match its .sha256.' }
if ((Get-Item -LiteralPath $setup).VersionInfo.ProductVersion -ne $report.version) { throw 'Setup and verification versions disagree.' }

if ($TestRoot) {
	$target = Join-Path $TestRoot 'App'; $data = Join-Path $TestRoot 'Data'
} else {
	$target = Join-Path $env:LOCALAPPDATA 'Programs\DisplayMind'; $data = Join-Path $env:LOCALAPPDATA 'DisplayMind'
	if ($InstallDirectory -and [System.IO.Path]::GetFullPath($InstallDirectory).TrimEnd('\') -ne $target) {
		throw "The setup program installs to $target. Run it from the packaged ZIP to keep a portable copy elsewhere."
	}
}
if ($DataDirectory -and -not $TestRoot) { $data = [System.IO.Path]::GetFullPath($DataDirectory) }
if (Test-Path -LiteralPath (Join-Path $data 'pending-change.json')) { throw 'An apply or Revert is in progress. Its recovery journal was left intact.' }
if (Test-Path -LiteralPath $data) {
	$recent = Get-ChildItem -LiteralPath $data -Filter 'restoring-*.json' -File | Where-Object { $_.LastWriteTimeUtc -gt [DateTime]::UtcNow.AddMinutes(-3) }
	if ($recent) { throw 'Recovery is in progress. Its snapshots were left intact.' }
}
$arguments = @('/S')
if ($Launch) { $arguments += '/LAUNCH' }
if ($TestRoot) { $arguments += "/TESTROOT=$TestRoot" }
$result = Invoke-Program -Program $setup -Arguments $arguments -TimeoutMs 180000
if ($result.ExitCode -ne 0) {
	$log = if ($TestRoot) { Join-Path $TestRoot 'setup.log' } else { Join-Path $env:TEMP 'DisplayMind-Setup.log' }
	$tail = if (Test-Path -LiteralPath $log) { (Get-Content -LiteralPath $log -Tail 5) -join "`n" } else { '' }
	throw "Setup failed (exit $($result.ExitCode)). The previous installation was left in place.`n$tail"
}
$installed = Join-Path $target 'DisplayMind.exe'
if ((Get-FileHash -LiteralPath $installed -Algorithm SHA256).Hash -ne $report.executableSha256) { throw 'Installed executable hash does not match the verified build.' }
[ordered]@{ version = $report.version; installedExecutable = $installed; setup = $setup; settingsPreserved = $data } | ConvertTo-Json

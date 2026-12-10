$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'verification.ps1')
$app = Join-Path $root 'dist\DisplayMind.exe'
$reportPath = Join-Path $root 'artifacts\verification.json'
if (-not (Test-Path -LiteralPath $reportPath)) { throw 'Run tools/preflight.ps1 before packaging.' }
$report = Get-Content -LiteralPath $reportPath -Raw | ConvertFrom-Json
if ($report.testsFailed -ne 0 -or (Get-FileHash -LiteralPath $app -Algorithm SHA256).Hash -ne $report.executableSha256) {
	throw 'The current executable has not passed preflight.'
}
if ($report.sourceSha256 -ne (Get-DisplayMindSourceHash $root)) { throw 'Source files changed after preflight. Rerun tools/preflight.ps1 before packaging.' }
$version = $report.version
$notices = Join-Path $root 'THIRD-PARTY-NOTICES.txt'
$license = Join-Path (Split-Path -Parent $root) 'LICENSE'

# The installer: one native executable with the app, license and notices embedded.
$built = Build-Setup -Root $root -ExecutablePath $app -VerificationPath $reportPath
$setup = Join-Path $root "dist\DisplayMind-Setup-$version-x64.exe"
Move-Item -LiteralPath $built -Destination $setup -Force
$setupVersion = (Get-Item -LiteralPath $setup).VersionInfo.ProductVersion
if ($setupVersion -ne $version) { throw "Setup program is version $setupVersion, expected $version." }
$setupHash = Write-Sha256File $setup

# The portable ZIP: the same app, license and notices, plus the Windows source.
$stage = Join-Path $root "artifacts\portable-$([Guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $stage -Force | Out-Null
Copy-Item -LiteralPath $app -Destination (Join-Path $stage 'DisplayMind.exe') -Force
Copy-Item -LiteralPath (Join-Path $root 'README.md') -Destination (Join-Path $stage 'README.md') -Force
Copy-Item -LiteralPath $license -Destination (Join-Path $stage 'LICENSE') -Force
Copy-Item -LiteralPath $notices -Destination (Join-Path $stage 'THIRD-PARTY-NOTICES.txt') -Force
Copy-Item -LiteralPath $reportPath -Destination (Join-Path $stage 'verification.json') -Force
$sourceRoot = Join-Path $stage 'source'
$windowsSource = Join-Path $sourceRoot 'Windows'
New-Item -ItemType Directory -Path $windowsSource -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $stage 'LICENSE') -Destination $sourceRoot
foreach ($inputPath in @('src','tests','tools','Resources','DisplayMind.vcxproj','DisplayMind.Tests.vcxproj','DisplayMind.Setup.vcxproj','app.rc','app.manifest','setup.rc','setup.manifest','README.md','THIRD-PARTY-NOTICES.txt','SOURCE.json','AGENTS.md','.gitignore')) {
	Copy-Item -LiteralPath (Join-Path $root $inputPath) -Destination $windowsSource -Recurse
}
$zip = Join-Path $root "dist\DisplayMind-Windows-$version-x64.zip"
New-ZipArchive -Destination $zip -Paths @((Join-Path $stage 'DisplayMind.exe'), (Join-Path $stage 'README.md'), (Join-Path $stage 'LICENSE'), (Join-Path $stage 'THIRD-PARTY-NOTICES.txt'), (Join-Path $stage 'verification.json'), $sourceRoot)
$zipHash = Write-Sha256File $zip
Remove-Item -LiteralPath $stage -Recurse -Force
[ordered]@{
	version = $version
	setup = $setup; setupSha256 = $setupHash
	portableZip = $zip; portableZipSha256 = $zipHash
	checksumFiles = @("$setup.sha256", "$zip.sha256")
} | ConvertTo-Json

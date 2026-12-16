param(
	[string]$InstallDirectory = (Join-Path $env:LOCALAPPDATA 'Programs\DisplayMind'),
	[string]$Summary,  # what this release changes, as one clause: the commit subject and the release notes
	[switch]$Verified,
	[switch]$PrepareOnly,
	[switch]$DryRun
)
# Windows release lane: verify, package (setup exe + portable ZIP, each with a .sha256), commit, tag windows-v<ver>, push with the
# configured origin URL (HTTPS or SSH), publish a GitHub release (never "latest": Mac releases own that), then install silently.
# -PrepareOnly checks and packages any checkout, including a detached CI commit, without publishing or installing.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$repo = Split-Path -Parent $root
. (Join-Path $PSScriptRoot 'verification.ps1')
function Git-Checked {
	$output = & git -C $repo @args
	if ($LASTEXITCODE -ne 0) { throw "Git failed: $($args -join ' ')" }
	return $output
}
if (-not $PrepareOnly) {
	$branch = (Git-Checked branch --show-current | Out-String).Trim()
	if ($branch -ne 'main') { throw "Release requires main, found $branch." }
	$origin = (Git-Checked remote get-url origin | Out-String).Trim()
	if (-not $origin) { throw 'No origin remote is configured.' }
	if (-not $Summary) { throw 'Pass -Summary with what this release changes; it becomes the commit subject and the release notes.' }
}
$version = Get-DisplayMindVersion $root
$tag = "windows-v$version"
$setupName = "DisplayMind-Setup-$version-x64.exe"
$zipName = "DisplayMind-Windows-$version-x64.zip"
$changes = @(Git-Checked status --porcelain --untracked-files=all)
foreach ($change in $changes) {
	if ($change -and $change.Substring(3) -notmatch '^(Windows/|README\.md$)') { throw "Unrelated change is preserved; release stopped: $change" }
}
if ($DryRun) {
	@("Verify Windows $version", 'Run preflight, installer checks and the updater end-to-end test',
		"Package $setupName and $zipName, each with a .sha256")
	if ($PrepareOnly) { return }
	@("Fetch $origin and require current main", 'Commit Windows/ and README.md', "Create $tag and push main + tag atomically",
		"gh release create $tag --latest=false with $setupName, $zipName and their .sha256 files",
		"Install silently with $setupName /S (settings and recovery preserved) to $InstallDirectory")
	return
}
if ($PrepareOnly -or -not $Verified) { & (Join-Path $PSScriptRoot 'preflight.ps1') }
$report = Get-Content -LiteralPath (Join-Path $root 'artifacts\verification.json') -Raw | ConvertFrom-Json
if ($report.version -ne $version -or $report.sourceSha256 -ne (Get-DisplayMindSourceHash $root)) { throw 'Current sources/version have not passed preflight.' }
& (Join-Path $PSScriptRoot 'package.ps1') | Out-Null
# Relaunched fixture apps must never check the live feed. The updater harness overrides this with its own loopback server.
$originalFeed = $env:DISPLAYMIND_UPDATE_FEED
try {
	$env:DISPLAYMIND_UPDATE_FEED = 'http://127.0.0.1:18100'
	$installJson = & (Join-Path $PSScriptRoot 'test-install.ps1') | Out-String
	if ($LASTEXITCODE -ne 0) { throw "Installer checks failed.`n$installJson" }
	Write-Utf8File (Join-Path $root 'artifacts\install-tests.json') $installJson
	$updateJson = & (Join-Path $PSScriptRoot 'test-update.ps1') | Out-String
	if ($LASTEXITCODE -ne 0) { throw "Updater checks failed.`n$updateJson" }
	Write-Utf8File (Join-Path $root 'artifacts\update-tests.json') $updateJson
} finally { $env:DISPLAYMIND_UPDATE_FEED = $originalFeed }
$assets = @($setupName, "$setupName.sha256", $zipName, "$zipName.sha256") | ForEach-Object { Join-Path $root "dist\$_" }
foreach ($asset in $assets) { if (-not (Test-Path -LiteralPath $asset)) { throw "Missing release asset $asset" } }
if ($PrepareOnly) { Write-Output "Prepared DisplayMind for Windows $version."; return }
Git-Checked fetch --tags origin | Out-Null
& git -C $repo merge-base --is-ancestor origin/main HEAD
if ($LASTEXITCODE -ne 0) { throw 'Remote main has newer work. Integrate it and rerun preflight before release.' }
Git-Checked add -- Windows README.md | Out-Null
& git -C $repo diff --cached --quiet
if ($LASTEXITCODE -eq 1) { Git-Checked commit -m "DisplayMind Windows ${version}: $Summary" | Out-Null }
elseif ($LASTEXITCODE -ne 0) { throw 'Could not inspect staged changes.' }
$existing = & git -C $repo rev-parse --verify --quiet "refs/tags/$tag^{commit}"
if ($LASTEXITCODE -eq 0) {
	if ($existing -ne (Git-Checked rev-parse HEAD | Out-String).Trim()) { throw "$tag already names a different commit." }
} else { Git-Checked tag -a $tag -m "DisplayMind Windows $version" | Out-Null }
Git-Checked push --atomic origin main $tag | Out-Null
& gh release create $tag --repo chere005/DisplayMind --title "DisplayMind for Windows $version" --notes "DisplayMind for Windows ${version}: $Summary. Download $setupName; verify with its .sha256." --latest=false @assets
if ($LASTEXITCODE -ne 0) { throw "gh release create failed. The tag is pushed; rerun after fixing gh to publish the release assets." }
& (Join-Path $PSScriptRoot 'install.ps1') -InstallDirectory $InstallDirectory -Launch | Out-Null
Write-Output "Released $tag and installed Windows $version."

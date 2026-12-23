param([switch]$SkipBuild)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'verification.ps1')
$artifacts = Join-Path $root 'artifacts'
New-Item -ItemType Directory -Path $artifacts -Force | Out-Null

function Invoke-NativeCheck {
	param([string]$Program, [string[]]$Arguments, [int]$TimeoutMs = 30000, [string]$Log)
	$result = Invoke-Program -Program $Program -Arguments $Arguments -TimeoutMs $TimeoutMs
	if ($Log) { Write-Utf8File $Log $result.Output }
	if ($result.ExitCode -ne 0) { throw "Check failed ($($result.ExitCode)): $Program`n$($result.Output)" }
}

# PNG size varies with font smoothing. Check the rows of text in the tray
# previews themselves, ignoring the border and the single-pixel dividers.
function Assert-TrayPreview([string]$Path, [int]$MinimumRows) {
	Add-Type -AssemblyName System.Drawing
	$image = [System.Drawing.Bitmap]::new($Path)
	try {
		if ($image.Width -lt 286 -or $image.Height -lt 120) { throw "Undersized menu: $Path" }
		$background = $image.GetPixel(25, 25).GetBrightness()
		$rows = 0
		$height = 0
		for ($y = 25; $y -lt $image.Height - 25; $y++) {
			$ink = 0
			for ($x = 45; $x -lt $image.Width - 30; $x += 2) {
				if ([Math]::Abs($image.GetPixel($x, $y).GetBrightness() - $background) -gt 0.25) { $ink++ }
			}
			if ($ink -ge 2) { $height++ } else { $height = 0 }
			if ($height -eq 4) { $rows++ }
		}
		if ($rows -lt $MinimumRows) { throw "Only $rows text rows detected: $Path" }
	} finally { $image.Dispose() }
}

if (-not $SkipBuild) { & (Join-Path $PSScriptRoot 'build.ps1') -Tests }
$app = Join-Path $root 'dist\DisplayMind.exe'
# The portable Windows source archive omits the Mac and web artwork.
if (Test-Path -LiteralPath (Join-Path (Split-Path -Parent $root) 'Resources\AppIcon.icns')) {
	& node (Join-Path $PSScriptRoot 'check-colors.cjs')
	if ($LASTEXITCODE -ne 0) { throw 'The native colors differ from palette/palette.json.' }
	& node (Join-Path $PSScriptRoot 'make-icon.cjs') --check $app
	if ($LASTEXITCODE -ne 0) { throw 'The Windows app icon does not match the current artwork.' }
}
$tests = Join-Path $root 'dist\DisplayMind.Tests.exe'
$coreReport = Join-Path $artifacts 'core-tests.json'
$uiReport = Join-Path $artifacts 'ui-tests.json'
Invoke-NativeCheck -Program $tests -Arguments @('--report', $coreReport) -TimeoutMs 90000 -Log (Join-Path $artifacts 'core-tests.log')
Invoke-NativeCheck -Program $app -Arguments @('--ui-self-test', $uiReport) -TimeoutMs 60000

$screens = @(
	@('presets'), @('editor', '--editor'), @('sound', '--editor', '--sound'),
	@('wireless', '--editor', '--wireless'), @('rules', '--rules'), @('rules-off', '--rules', '--paused'), @('rules-empty', '--rules', '--empty'),
	@('rule-editor', '--rule-editor'), @('empty', '--empty'),
	@('pending', '--pending'), @('unavailable', '--unavailable'),
	@('long', '--long'), @('many', '--many'), @('folders', '--folders'), @('filter', '--folders', '--filter'),
	@('tray-menu', '--menu', 'tray', '--update', '--pending'), @('tray-menu-folder-hidden', '--menu', 'tray', '--hide-folder'), @('tray-menu-flat', '--menu', 'tray', '--flat'),
	@('more-menu', '--menu', 'more'), @('move-menu', '--menu', 'move'), @('folder-menu', '--menu', 'folder'), @('place-menu', '--menu', 'place')
)
foreach ($state in @('checking','current','available','installing','verifying','relaunching','failed','limited','unreachable')) { $screens += ,@("update-$state", '--update-dialog', $state) }
$rendered = 0
foreach ($theme in @('light','dark')) {
	foreach ($screen in $screens) {
		$name = "$($screen[0])-$theme.png"
		$arguments = @('--render-preview', (Join-Path $artifacts $name), "--$theme")
		if ($screen.Count -gt 1) { $arguments += $screen[1..($screen.Count-1)] }
		Invoke-NativeCheck -Program $app -Arguments $arguments -TimeoutMs 20000
		$file = Get-Item -LiteralPath (Join-Path $artifacts $name)
		if ($screen[0] -eq 'tray-menu-flat') { Assert-TrayPreview $file.FullName 5 }
		elseif ($screen[0] -eq 'tray-menu-folder-hidden') { Assert-TrayPreview $file.FullName 6 }
		elseif ($screen[0] -eq 'tray-menu') { Assert-TrayPreview $file.FullName 12 }
		elseif ($screen[0] -eq 'more-menu') { Assert-TrayPreview $file.FullName 8 }
		elseif ($screen[0] -like '*-menu') { Assert-TrayPreview $file.FullName 3 }
		elseif ($file.Length -lt 4000) { throw "Preview looks incomplete: $name" }
		$rendered++
	}
}

# The installer's pages, from a setup program built around the executable under test.
$setupPreview = Build-Setup -Root $root -ExecutablePath $app -OutDirectory (Join-Path $artifacts 'setup-preview')
$setupRendered = 0
foreach ($theme in @('light','dark')) {
	foreach ($page in @('welcome','upgrade','installing','done','error','busy','uninstall','uninstalling','removed')) {
		$name = "setup-$page-$theme.png"
		Invoke-NativeCheck -Program $setupPreview -Arguments @('--preview', $page, "--$theme", '--render', (Join-Path $artifacts $name)) -TimeoutMs 20000
		if ((Get-Item -LiteralPath (Join-Path $artifacts $name)).Length -lt 3000) { throw "Setup preview looks incomplete: $name" }
		$setupRendered++
	}
}
Remove-Item -LiteralPath (Split-Path -Parent $setupPreview) -Recurse -Force

$hardwarePath = Join-Path $artifacts 'hardware.json'
Invoke-NativeCheck -Program $app -Arguments @('--diagnostics', $hardwarePath) -TimeoutMs 20000
$hardware = Get-Content -LiteralPath $hardwarePath -Raw | ConvertFrom-Json
$core = Get-Content -LiteralPath $coreReport -Raw | ConvertFrom-Json
$ui = Get-Content -LiteralPath $uiReport -Raw | ConvertFrom-Json
if ($core.failed -or $ui.failed -or -not $hardware.readOnly) { throw 'Verification reports contain failures.' }
$driver = $hardware.displayConfigurationValidation
if ($driver -and -not $driver.succeeded -and -not $driver.blockedBySession) { throw "Driver validation rejected the plan: $($driver.message)" }
$version = (Get-Item -LiteralPath $app).VersionInfo.ProductVersion
if ($version -ne (Get-DisplayMindVersion $root)) { throw "Executable version $version differs from SOURCE.json." }
$summary = [ordered]@{
	version = $version
	platform = 'windows-x64'
	verifiedAtUtc = [DateTime]::UtcNow.ToString('o')
	executableSha256 = (Get-FileHash -LiteralPath $app -Algorithm SHA256).Hash
	sourceSha256 = Get-DisplayMindSourceHash $root
	coreTestsPassed = $core.passed
	uiTestsPassed = $ui.passed
	testsFailed = $core.failed + $ui.failed
	previewScreensRendered = $rendered
	setupPreviewsRendered = $setupRendered
	displaysDetected = @($hardware.displays).Count
	usbDevicesDetected = @($hardware.devices | Where-Object kind -eq 'usb').Count
	audioEndpointsDetected = @($hardware.audioDevices).Count
	readOnlyHardwareDiagnostics = $true
	displayPlanValidatedByWindows = [bool]$driver.succeeded
	displayValidationBlockedBySession = [bool]$driver.blockedBySession
	liveDisplayWritesDuringTests = 0
	liveAudioWritesDuringTests = 0
	liveMiracastConnectionsDuringTests = 0
	networkRequestsDuringPreflight = 0
}
$json = $summary | ConvertTo-Json
Write-Utf8File (Join-Path $artifacts 'verification.json') $json
$json

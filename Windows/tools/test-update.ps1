# End-to-end updater test against a loopback fixture feed (tools/fixture-feed.ps1). Nothing leaves 127.0.0.1, and the install is
# redirected into %TEMP% with the setup program's /TESTROOT, so the real install, Start menu and uninstall entry are untouched.
# A fixture app and setup one patch version newer are built from the same sources with /p:DmVersion.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'verification.ps1')
$report = Get-Content -LiteralPath (Join-Path $root 'artifacts\verification.json') -Raw | ConvertFrom-Json
$version = $report.version
$setup = Join-Path $root "dist\DisplayMind-Setup-$version-x64.exe"
if (-not (Test-Path -LiteralPath $setup)) { throw 'Run tools/package.ps1 first.' }
$parts = $version.Split('.'); $newVersion = "$($parts[0]).$($parts[1]).$([int]$parts[2] + 1)"  # one patch newer than the build under test
$work = Join-Path ([System.IO.Path]::GetTempPath()) ('DisplayMind-update-test-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$feedRoot = Join-Path $work 'feed'
New-Item -ItemType Directory -Path $feedRoot -Force | Out-Null
$results = New-Object System.Collections.ArrayList
$feedProcess = $null
function Test([string]$Name, [scriptblock]$Body) {
	try { & $Body; [void]$results.Add([pscustomobject]@{ name = $Name; passed = $true }) }
	catch { [void]$results.Add([pscustomobject]@{ name = $Name; passed = $false; error = "$($_.Exception.Message)" }) }
}
function Assert([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Get-TestKey([string]$TestRoot) {
	[int64]$hash = 2166136261
	foreach ($c in [System.IO.Path]::GetFullPath($TestRoot).ToLowerInvariant().ToCharArray()) { $x = $hash -bxor [int64][int]$c; $hash = ((($x -shl 24) -band 4294967295L) + ($x * 403)) -band 4294967295L }
	return "HKCU:\Software\DisplayMind-Test\$hash"
}
function Wait-Until([scriptblock]$Condition, [int]$Seconds = 30) {
	$until = [DateTime]::UtcNow.AddSeconds($Seconds)
	while ([DateTime]::UtcNow -lt $until) { if (& $Condition) { return $true }; Start-Sleep -Milliseconds 250 }
	return $false
}
function Get-RunningIn([string]$Folder) { return @(Get-Process -Name DisplayMind -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith($Folder, [System.StringComparison]::OrdinalIgnoreCase) }) }
function Install-Version([string]$TestRoot) {
	$run = Invoke-Program -Program $setup -Arguments @('/S', "/TESTROOT=$TestRoot") -TimeoutMs 120000
	if ($run.ExitCode -ne 0) { throw "fixture install failed ($($run.ExitCode))" }
}
function Invoke-Update([string]$TestRoot, [int]$Port, [string]$Result) {
	$exe = Join-Path $TestRoot 'App\DisplayMind.exe'
	return Invoke-Program -Program $exe -Arguments @('--install-update', $Result, '--data-dir', (Join-Path $TestRoot 'Data')) -TimeoutMs 120000 -Environment @{ DISPLAYMIND_UPDATE_FEED = "http://127.0.0.1:$Port"; DISPLAYMIND_SETUP_TESTROOT = $TestRoot }
}
function Publish-Release([int]$Port, [string]$Tag, [string]$SetupFile, [string]$Hash) {
	$name = "DisplayMind-Setup-$($Tag.Substring(9))-x64.exe"
	$folder = Join-Path $feedRoot "download\$Tag"
	New-Item -ItemType Directory -Path $folder -Force | Out-Null
	Copy-Item -LiteralPath $SetupFile -Destination (Join-Path $folder $name) -Force
	if (-not $Hash) { $Hash = (Get-FileHash -LiteralPath $SetupFile -Algorithm SHA256).Hash.ToLowerInvariant() }
	Write-Utf8File (Join-Path $folder "$name.sha256") "$Hash  $name`n"
	$base = "http://127.0.0.1:$Port/download/$Tag"
	$release = @{ tag_name = $Tag; draft = $false; prerelease = $false; body = "Fixture release $Tag"; assets = @(
		@{ name = $name; state = 'uploaded'; browser_download_url = "$base/$name" },
		@{ name = "$name.sha256"; state = 'uploaded'; browser_download_url = "$base/$name.sha256" }) }
	Write-Utf8File (Join-Path $feedRoot 'releases.json') (ConvertTo-Json -InputObject @($release) -Depth 6)
}

try {
	$port = 18100 + (Get-Random -Maximum 700)
	# Fixture app and setup at $newVersion, built from the same sources.
	$fixtureDir = Join-Path $work 'fixture-build'
	New-Item -ItemType Directory -Path $fixtureDir -Force | Out-Null
	$msbuild = Get-MSBuildPath
	$intermediate = Join-Path $root ('build\fixture-app-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
	$build = Invoke-Program -Program $msbuild -Arguments @((Join-Path $root 'DisplayMind.vcxproj'), '/nologo', '/verbosity:minimal', '/m:1', '/t:Rebuild', '/p:Configuration=Release', '/p:Platform=x64', "/p:DmVersion=$newVersion", ('/p:OutDir=' + $fixtureDir + '\'), ('/p:IntDir=' + $intermediate + '\')) -TimeoutMs 400000
	if (Test-Path -LiteralPath $intermediate) { Remove-Item -LiteralPath $intermediate -Recurse -Force -ErrorAction SilentlyContinue }
	if ($build.ExitCode -ne 0) { throw "fixture app build failed`n$($build.Output)" }
	$setupDir = Join-Path $work 'fixture-setup'
	$fixtureSetup = Build-Setup -Root $root -ExecutablePath (Join-Path $fixtureDir 'DisplayMind.exe') -OutDirectory $setupDir -DmVersion $newVersion
	Assert ((Get-Item -LiteralPath $fixtureSetup).VersionInfo.ProductVersion -eq $newVersion) 'fixture setup has the wrong version'

	$feedProcess = Start-Process -FilePath powershell.exe -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File',(Join-Path $PSScriptRoot 'fixture-feed.ps1'),'-Root',$feedRoot,'-Port',$port) -WindowStyle Hidden -PassThru
	Publish-Release $port "windows-v$newVersion" $fixtureSetup $null
	Assert (Wait-Until { Test-Path -LiteralPath (Join-Path $feedRoot 'ready') } 20) 'the fixture feed did not start'

	Test 'a newer Windows release is downloaded, verified, installed and the app reopens' {
		$r = Join-Path $work 'ok'; New-Item -ItemType Directory -Path (Join-Path $r 'Data') -Force | Out-Null
		Install-Version $r
		Write-Utf8File (Join-Path $r 'Data\settings.json') '{"keep":"me"}'
		$appDir = Join-Path $r 'App'
		$old = Start-Process -FilePath (Join-Path $appDir 'DisplayMind.exe') -ArgumentList '--background','--data-dir',('"' + (Join-Path $r 'Data') + '"') -PassThru
		Start-Sleep -Seconds 2
		$result = Join-Path $r 'result.json'
		$run = Invoke-Update $r $port $result
		Assert ($run.ExitCode -eq 0) "exit $($run.ExitCode): $($run.Output)"
		$status = Get-Content -LiteralPath $result -Raw | ConvertFrom-Json
		Assert ($status.status -eq 'installing') "status was $($status.status): $($status.message)"
		$key = (Get-TestKey $r) + '\Uninstall\DisplayMind'
		Assert (Wait-Until { (Test-Path -LiteralPath $key) -and ((Get-ItemProperty -LiteralPath $key).DisplayVersion -eq $newVersion) } 60) 'the new version was not installed'
		Assert ((Get-Item -LiteralPath (Join-Path $appDir 'DisplayMind.exe')).VersionInfo.ProductVersion -eq $newVersion) 'the installed executable is not the new version'
		Assert (Wait-Until { (Get-RunningIn $appDir).Count -ge 1 } 20) 'the updated app was not reopened'
		Assert ([System.IO.File]::ReadAllText((Join-Path $r 'Data\settings.json')) -eq '{"keep":"me"}') 'settings were changed'
		Get-Process -Name DisplayMind -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith($appDir, [System.StringComparison]::OrdinalIgnoreCase) } | Stop-Process -Force
		Start-Sleep -Milliseconds 500
	}

	Test 'an up-to-date copy downloads nothing' {
		$r = Join-Path $work 'current'; New-Item -ItemType Directory -Path (Join-Path $r 'Data') -Force | Out-Null
		Install-Version $r
		Publish-Release $port "windows-v$version" $setup $null
		Remove-Item -LiteralPath (Join-Path $feedRoot 'requests.log') -ErrorAction SilentlyContinue
		$result = Join-Path $r 'result.json'
		$run = Invoke-Update $r $port $result
		Assert ($run.ExitCode -eq 0) "exit $($run.ExitCode)"
		Assert ((Get-Content -LiteralPath $result -Raw | ConvertFrom-Json).status -eq 'current') 'expected current'
		Assert (-not ((Get-Content -LiteralPath (Join-Path $feedRoot 'requests.log') -Raw) -match '/download/')) 'something was downloaded'
	}

	Test 'a wrong checksum is refused and the installed copy stays' {
		$r = Join-Path $work 'badhash'; New-Item -ItemType Directory -Path (Join-Path $r 'Data') -Force | Out-Null
		Install-Version $r
		Publish-Release $port "windows-v$newVersion" $fixtureSetup ('0' * 64)
		$result = Join-Path $r 'result.json'
		$run = Invoke-Update $r $port $result
		Assert ($run.ExitCode -ne 0) 'a tampered download was accepted'
		Assert ((Get-Content -LiteralPath $result -Raw | ConvertFrom-Json).status -eq 'failed') 'expected failed'
		Assert ((Get-Item -LiteralPath (Join-Path $r 'App\DisplayMind.exe')).VersionInfo.ProductVersion -eq $version) 'the installed copy changed'
	}

	Test 'a pending change blocks the update before anything is downloaded' {
		$r = Join-Path $work 'pending'; New-Item -ItemType Directory -Path (Join-Path $r 'Data') -Force | Out-Null
		Install-Version $r
		Publish-Release $port "windows-v$newVersion" $fixtureSetup $null
		Write-Utf8File (Join-Path $r 'Data\pending-change.json') '{"journal":"kept"}'
		Remove-Item -LiteralPath (Join-Path $feedRoot 'requests.log') -ErrorAction SilentlyContinue
		$result = Join-Path $r 'result.json'
		$run = Invoke-Update $r $port $result
		Assert ($run.ExitCode -ne 0) 'the update ran during a pending change'
		Assert (([System.IO.File]::ReadAllText((Join-Path $r 'Data\pending-change.json'))) -eq '{"journal":"kept"}') 'the journal was touched'
		Assert ((Get-Item -LiteralPath (Join-Path $r 'App\DisplayMind.exe')).VersionInfo.ProductVersion -eq $version) 'the installed copy changed'
	}

	Test 'a rate-limited feed backs off without downloading' {
		$r = Join-Path $work 'limited'; New-Item -ItemType Directory -Path (Join-Path $r 'Data') -Force | Out-Null
		Install-Version $r
		Write-Utf8File (Join-Path $feedRoot 'releases.status') '429 120'
		Remove-Item -LiteralPath (Join-Path $feedRoot 'requests.log') -ErrorAction SilentlyContinue
		$result = Join-Path $r 'result.json'
		$run = Invoke-Update $r $port $result
		Remove-Item -LiteralPath (Join-Path $feedRoot 'releases.status') -Force
		Assert ($run.ExitCode -ne 0) 'expected a non-zero exit'
		Assert ((Get-Content -LiteralPath $result -Raw | ConvertFrom-Json).status -eq 'limited') 'expected limited'
		Assert (-not ((Get-Content -LiteralPath (Join-Path $feedRoot 'requests.log') -Raw) -match '/download/')) 'something was downloaded'
	}
} finally {
	if ($feedProcess -and -not $feedProcess.HasExited) { Stop-Process -Id $feedProcess.Id -Force -ErrorAction SilentlyContinue }
	Get-Process -Name DisplayMind -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path -like '*DisplayMind-update-test-*' } | Stop-Process -Force -ErrorAction SilentlyContinue
	Remove-SetupTestRegistry
	Start-Sleep -Milliseconds 500
	Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
$failed = @($results | Where-Object { -not $_.passed })
$summary = [ordered]@{ passed = $results.Count - $failed.Count; failed = $failed.Count; results = $results }
$summary | ConvertTo-Json -Depth 4
if ($failed.Count -or $results.Count -eq 0) { exit 1 }

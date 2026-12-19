# Installer checks. Every scenario runs the packaged setup program with /TESTROOT inside %TEMP%: the install folder, data folder,
# Start menu folder and the uninstall/Run registry keys (HKCU\Software\DisplayMind-Test) are all redirected, so the real
# %LOCALAPPDATA%\Programs\DisplayMind, the real Start menu and the real uninstall entry are never touched.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'verification.ps1')
$report = Get-Content -LiteralPath (Join-Path $root 'artifacts\verification.json') -Raw | ConvertFrom-Json
$version = $report.version
$setup = Join-Path $root "dist\DisplayMind-Setup-$version-x64.exe"
if (-not (Test-Path -LiteralPath $setup)) { & (Join-Path $PSScriptRoot 'package.ps1') | Out-Null }
$app = Join-Path $root 'dist\DisplayMind.exe'
$appHash = (Get-FileHash -LiteralPath $app -Algorithm SHA256).Hash
if ($appHash -ne $report.executableSha256) { throw 'The executable has not passed preflight.' }
$published = (Get-Content -LiteralPath "$setup.sha256" -Raw).Trim().Split(' ')[0]
if ((Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash.ToLowerInvariant() -ne $published) { throw 'The setup program does not match its .sha256.' }

$results = New-Object System.Collections.ArrayList
$roots = New-Object System.Collections.ArrayList
function Test([string]$Name, [scriptblock]$Body) {
	try { & $Body; [void]$results.Add([pscustomobject]@{ name = $Name; passed = $true }) }
	catch { [void]$results.Add([pscustomobject]@{ name = $Name; passed = $false; error = "$($_.Exception.Message)" }) }
}
function Assert([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function New-TestRoot {
	$path = Join-Path ([System.IO.Path]::GetTempPath()) ('DisplayMind-install-test-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
	New-Item -ItemType Directory -Path (Join-Path $path 'Data') -Force | Out-Null
	[void]$roots.Add($path); return $path
}
# FNV-1a over the lower-case folder name: the registry subtree the setup program uses for this /TESTROOT.
function Get-TestKey([string]$TestRoot) {
	[int64]$hash = 2166136261
	foreach ($c in [System.IO.Path]::GetFullPath($TestRoot).ToLowerInvariant().ToCharArray()) { $x = $hash -bxor [int64][int]$c; $hash = ((($x -shl 24) -band 4294967295L) + ($x * 403)) -band 4294967295L }
	return "HKCU:\Software\DisplayMind-Test\$hash"
}
function Invoke-Setup([string]$TestRoot, [string[]]$Arguments, [string]$Program = $setup) {
	return Invoke-Program -Program $Program -Arguments ($Arguments + "/TESTROOT=$TestRoot") -TimeoutMs 120000
}
function Wait-Until([scriptblock]$Condition, [int]$Seconds = 20) {
	$until = [DateTime]::UtcNow.AddSeconds($Seconds)
	while ([DateTime]::UtcNow -lt $until) { if (& $Condition) { return $true }; Start-Sleep -Milliseconds 250 }
	return $false
}
function Get-RunningIn([string]$Folder) {
	return @(Get-Process -Name DisplayMind -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith($Folder, [System.StringComparison]::OrdinalIgnoreCase) })
}
function Write-Seed([string]$Path, [string]$Text) { Write-Utf8File $Path $Text }
$sentinel = '{"preserve":"settings and recovery history"}'

try {
	Test 'fresh install lays down files, shortcut and uninstall entry' {
		$r = New-TestRoot
		$run = Invoke-Setup $r @('/S')
		Assert ($run.ExitCode -eq 0) "exit $($run.ExitCode)"
		foreach ($name in 'DisplayMind.exe','README.md','LICENSE','THIRD-PARTY-NOTICES.txt','verification.json','Uninstall.exe') { Assert (Test-Path -LiteralPath (Join-Path $r "App\$name")) "missing $name" }
		Assert ((Get-FileHash -LiteralPath (Join-Path $r 'App\DisplayMind.exe')).Hash -eq $appHash) 'installed executable differs from the verified build'
		Assert ((Get-Content -LiteralPath (Join-Path $r 'App\LICENSE') -Raw) -eq (Get-Content -LiteralPath (Join-Path (Split-Path -Parent $root) 'LICENSE') -Raw)) 'LICENSE differs'
		Assert ((Get-Content -LiteralPath (Join-Path $r 'App\THIRD-PARTY-NOTICES.txt') -Raw) -match 'MIT License') 'notices missing'
		Assert (Test-Path -LiteralPath (Join-Path $r 'StartMenu\UtilityMind\DisplayMind.lnk')) 'Start menu shortcut missing'
		$shell = New-Object -ComObject WScript.Shell
		Assert ($shell.CreateShortcut((Join-Path $r 'StartMenu\UtilityMind\DisplayMind.lnk')).TargetPath -eq (Join-Path $r 'App\DisplayMind.exe')) 'shortcut target is wrong'
		$key = Get-ItemProperty -LiteralPath ((Get-TestKey $r) + '\Uninstall\DisplayMind')
		Assert ($key.DisplayName -eq 'DisplayMind' -and $key.DisplayVersion -eq $version -and $key.Publisher -eq 'Sean Cheren') 'uninstall identity is wrong'
		Assert ($key.InstallLocation -eq (Join-Path $r 'App') -and $key.DisplayIcon -eq ((Join-Path $r 'App\DisplayMind.exe') + ',0')) 'uninstall paths are wrong'
		Assert ($key.EstimatedSize -gt 100) 'EstimatedSize missing'
		Assert ($key.UninstallString -like '*Uninstall.exe" /UNINSTALL' -and $key.QuietUninstallString -like '*Uninstall.exe" /UNINSTALL /S') 'uninstall commands are wrong'
		Assert (-not (Get-ChildItem -LiteralPath (Join-Path $r 'App') -Filter '*.new' ) -and -not (Get-ChildItem -LiteralPath (Join-Path $r 'App') -Filter '*.previous') -and -not (Get-ChildItem -LiteralPath (Join-Path $r 'App') -Filter 'diagnostics-*')) 'temporary files were left behind'
		Assert (-not (Test-Path -LiteralPath (Join-Path $r 'Data\settings.json'))) 'setup must not create settings'
	}

	Test 'upgrading in place keeps data, prior folders and the Open at login registration' {
		$r = New-TestRoot
		$data = Join-Path $r 'Data'; $appDir = Join-Path $r 'App'
		New-Item -ItemType Directory -Path (Join-Path $appDir 'previous-20260101-000000-aaaa') -Force | Out-Null
		Write-Seed (Join-Path $appDir 'DisplayMind.exe') 'version 0.3.0'; Write-Seed (Join-Path $appDir 'README.md') 'previous version'
		Write-Seed (Join-Path $appDir 'previous-20260101-000000-aaaa\README.md') 'older'
		Write-Seed (Join-Path $data 'settings.json') $sentinel; Write-Seed (Join-Path $data 'restoring-old.json') $sentinel
		(Get-Item -LiteralPath (Join-Path $data 'restoring-old.json')).LastWriteTimeUtc = [DateTime]::UtcNow.AddDays(-1)
		$runKey = (Get-TestKey $r) + '\Run'
		New-Item -Path $runKey -Force | Out-Null
		$login = '"' + (Join-Path $appDir 'DisplayMind.exe') + '" --background'
		Set-ItemProperty -LiteralPath $runKey -Name DisplayMind -Value $login
		Write-Seed (Join-Path $r 'StartMenu\DisplayMind.lnk') 'old top-level shortcut'
		$run = Invoke-Setup $r @('/S')
		Assert ($run.ExitCode -eq 0) "exit $($run.ExitCode)"
		Assert (-not (Test-Path -LiteralPath (Join-Path $r 'StartMenu\DisplayMind.lnk'))) 'old top-level shortcut was not removed'
		Assert (Test-Path -LiteralPath (Join-Path $r 'StartMenu\UtilityMind\DisplayMind.lnk')) 'shortcut missing from the UtilityMind folder'
		Assert ((Get-FileHash -LiteralPath (Join-Path $appDir 'DisplayMind.exe')).Hash -eq $appHash) 'executable was not replaced'
		Assert ([System.IO.File]::ReadAllText((Join-Path $data 'settings.json')) -eq $sentinel -and [System.IO.File]::ReadAllText((Join-Path $data 'restoring-old.json')) -eq $sentinel) 'data was changed'
		Assert ([System.IO.File]::ReadAllText((Join-Path $appDir 'previous-20260101-000000-aaaa\README.md')) -eq 'older') 'earlier backups were touched'
		Assert ((Get-ItemProperty -LiteralPath $runKey).DisplayMind -eq $login) 'Open at login registration changed'
		Assert ((Get-Content -LiteralPath (Join-Path $appDir 'README.md') -Raw) -ne 'previous version') 'README was not updated'
		$again = Invoke-Setup $r @('/S'); Assert ($again.ExitCode -eq 0) 'installing the same version twice failed'
	}

	foreach ($journal in @('pending-change.json', 'restoring-active.json')) {
		Test "an active $journal blocks install and leaves everything alone" {
			$r = New-TestRoot
			$first = Invoke-Setup $r @('/S'); Assert ($first.ExitCode -eq 0) 'setup fixture install failed'
			$exe = Join-Path $r 'App\DisplayMind.exe'
			[System.IO.File]::AppendAllText($exe, '')  # no change; recorded hash below
			Write-Seed (Join-Path $r 'App\README.md') 'marker'
			$before = (Get-FileHash -LiteralPath $exe).Hash
			Write-Seed (Join-Path $r "Data\$journal") $sentinel
			$run = Invoke-Setup $r @('/S')
			Assert ($run.ExitCode -eq 2) "expected exit 2, got $($run.ExitCode)"
			Assert ((Get-FileHash -LiteralPath $exe).Hash -eq $before -and (Get-Content -LiteralPath (Join-Path $r 'App\README.md') -Raw) -eq 'marker') 'installed files changed'
			Assert ([System.IO.File]::ReadAllText((Join-Path $r "Data\$journal")) -eq $sentinel) 'journal was touched'
			$uninstall = Invoke-Setup $r @('/UNINSTALL','/S') (Join-Path $r 'App\Uninstall.exe')
			Assert ($uninstall.ExitCode -eq 2 -and (Test-Path -LiteralPath $exe)) 'uninstall ignored the guard'
		}
	}

	Test 'a failure mid-install rolls every file back' {
		$r = New-TestRoot
		$appDir = Join-Path $r 'App'; New-Item -ItemType Directory -Path $appDir -Force | Out-Null
		Write-Seed (Join-Path $appDir 'DisplayMind.exe') 'old executable'; Write-Seed (Join-Path $appDir 'README.md') 'old readme'
		$hold = [System.IO.File]::Open((Join-Path $appDir 'README.md'), [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
		try { $run = Invoke-Setup $r @('/S') } finally { $hold.Dispose() }
		Assert ($run.ExitCode -eq 1) "expected exit 1, got $($run.ExitCode)"
		Assert ((Get-Content -LiteralPath (Join-Path $appDir 'DisplayMind.exe') -Raw) -eq 'old executable' -and (Get-Content -LiteralPath (Join-Path $appDir 'README.md') -Raw) -eq 'old readme') 'previous files were not restored'
		Assert (-not (Get-ChildItem -LiteralPath $appDir -Filter '*.new') -and -not (Get-ChildItem -LiteralPath $appDir -Filter '*.previous')) 'rollback left temporary files'
		Assert (-not (Test-Path -LiteralPath ((Get-TestKey $r) + '\Uninstall\DisplayMind'))) 'a failed install registered itself'
	}

	Test 'setup closes a running DisplayMind safely and reopens it' {
		$r = New-TestRoot
		$first = Invoke-Setup $r @('/S'); Assert ($first.ExitCode -eq 0) 'setup fixture install failed'
		$appDir = Join-Path $r 'App'; $exe = Join-Path $appDir 'DisplayMind.exe'
		$old = Start-Process -FilePath $exe -ArgumentList '--background','--data-dir',('"' + (Join-Path $r 'Data') + '"') -PassThru
		Assert (Wait-Until { (Get-RunningIn $appDir).Count -ge 1 } 10) 'the fixture app did not start'
		Start-Sleep -Seconds 2
		$run = Invoke-Setup $r @('/S','/UPDATE','/RELAUNCH')
		Assert ($run.ExitCode -eq 0) "exit $($run.ExitCode)"
		Assert ($old.HasExited) 'the old process was left running'
		Assert (Wait-Until { (Get-RunningIn $appDir).Count -ge 1 } 10) 'DisplayMind was not reopened'
		$uninstall = Invoke-Setup $r @('/UNINSTALL','/S') (Join-Path $appDir 'Uninstall.exe')
		Assert ($uninstall.ExitCode -eq 0) "uninstall exit $($uninstall.ExitCode)"
		Assert (Wait-Until { (Get-RunningIn $appDir).Count -eq 0 } 10) 'uninstall left DisplayMind running'
	}

	Test 'uninstall removes the app, shortcut, Run value and entry but keeps data' {
		$r = New-TestRoot
		$first = Invoke-Setup $r @('/S'); Assert ($first.ExitCode -eq 0) 'setup fixture install failed'
		Write-Seed (Join-Path $r 'Data\settings.json') $sentinel
		$runKey = (Get-TestKey $r) + '\Run'; New-Item -Path $runKey -Force | Out-Null
		Set-ItemProperty -LiteralPath $runKey -Name DisplayMind -Value ('"' + (Join-Path $r 'App\DisplayMind.exe') + '" --background')
		Write-Seed (Join-Path $r 'StartMenu\DisplayMind.lnk') 'old top-level shortcut'
		$run = Invoke-Setup $r @('/UNINSTALL','/S') (Join-Path $r 'App\Uninstall.exe')
		Assert ($run.ExitCode -eq 0) "exit $($run.ExitCode)"
		Assert (Wait-Until { -not (Test-Path -LiteralPath (Join-Path $r 'App')) } 25) 'the install folder was not removed'
		Assert (-not (Test-Path -LiteralPath (Join-Path $r 'StartMenu\UtilityMind\DisplayMind.lnk'))) 'shortcut remains'
		Assert (-not (Test-Path -LiteralPath (Join-Path $r 'StartMenu\DisplayMind.lnk'))) 'old top-level shortcut remains'
		Assert (-not (Test-Path -LiteralPath (Join-Path $r 'StartMenu\UtilityMind'))) 'the empty UtilityMind folder remains'
		Assert (-not (Test-Path -LiteralPath ((Get-TestKey $r) + '\Uninstall\DisplayMind'))) 'uninstall entry remains'
		Assert ($null -eq (Get-ItemProperty -LiteralPath $runKey -ErrorAction SilentlyContinue).DisplayMind) 'Open at login value remains'
		Assert ([System.IO.File]::ReadAllText((Join-Path $r 'Data\settings.json')) -eq $sentinel) 'uninstall deleted the data folder'
	}

	Test 'uninstall with /DELETEDATA removes data and leaves foreign Run values and files' {
		$r = New-TestRoot
		$first = Invoke-Setup $r @('/S'); Assert ($first.ExitCode -eq 0) 'setup fixture install failed'
		Write-Seed (Join-Path $r 'Data\settings.json') $sentinel
		Write-Seed (Join-Path $r 'App\user-note.txt') 'mine'
		Write-Seed (Join-Path $r 'StartMenu\UtilityMind\HomeMind.lnk') 'another UtilityMind app'
		$runKey = (Get-TestKey $r) + '\Run'; New-Item -Path $runKey -Force | Out-Null
		Set-ItemProperty -LiteralPath $runKey -Name DisplayMind -Value '"C:\Portable\DisplayMind.exe" --background'
		$run = Invoke-Setup $r @('/UNINSTALL','/S','/DELETEDATA') (Join-Path $r 'App\Uninstall.exe')
		Assert ($run.ExitCode -eq 0) "exit $($run.ExitCode)"
		Assert (Wait-Until { -not (Test-Path -LiteralPath (Join-Path $r 'App\Uninstall.exe')) } 25) 'the uninstaller was not removed'
		Assert (-not (Test-Path -LiteralPath (Join-Path $r 'Data'))) 'data was not deleted'
		Assert ((Get-ItemProperty -LiteralPath $runKey).DisplayMind -like '*C:\Portable*') 'a Run value for another copy was removed'
		Assert ((Get-Content -LiteralPath (Join-Path $r 'App\user-note.txt') -Raw) -eq 'mine') 'a file the user added was deleted'
		Assert (-not (Test-Path -LiteralPath (Join-Path $r 'StartMenu\UtilityMind\DisplayMind.lnk'))) 'shortcut remains'
		Assert ((Get-Content -LiteralPath (Join-Path $r 'StartMenu\UtilityMind\HomeMind.lnk') -Raw) -eq 'another UtilityMind app') 'another app''s shortcut in the UtilityMind folder was removed'
	}

	Test 'setup refuses a test root outside the temporary folder' {
		$run = Invoke-Program -Program $setup -Arguments @('/S', '/TESTROOT=C:\DisplayMind-not-a-test') -TimeoutMs 30000
		Assert ($run.ExitCode -eq 1) "expected exit 1, got $($run.ExitCode)"
		Assert (-not (Test-Path -LiteralPath 'C:\DisplayMind-not-a-test')) 'a folder outside %TEMP% was created'
	}
} finally {
	Get-Process -Name DisplayMind -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path -like '*DisplayMind-install-test-*' } | Stop-Process -Force -ErrorAction SilentlyContinue
	Remove-SetupTestRegistry
	Start-Sleep -Milliseconds 500
	foreach ($path in $roots) { Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue }
}
$failed = @($results | Where-Object { -not $_.passed })
$summary = [ordered]@{ passed = $results.Count - $failed.Count; failed = $failed.Count; setup = $setup; results = $results }
$summary | ConvertTo-Json -Depth 4
if ($failed.Count) { exit 1 }

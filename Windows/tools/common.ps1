# Helpers shared by the Windows tools. Everything here runs under Windows PowerShell 5.1 (powershell.exe) and PowerShell 7.
function Get-DisplayMindVersion([string]$Root) {
	$version = (Get-Content -LiteralPath (Join-Path $Root 'SOURCE.json') -Raw | ConvertFrom-Json).windowsVersion
	if ($version -notmatch '^\d+\.\d+\.\d+$') { throw "SOURCE.json has an invalid windowsVersion: $version" }
	return $version
}

function Get-MSBuildPath {
	$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
	if (-not (Test-Path -LiteralPath $vswhere)) { throw 'Visual Studio 2022 C++ Build Tools with Windows 10/11 SDK are required.' }
	# Not `| Select-Object -First 1`: that can stop vswhere early and leave $LASTEXITCODE at -1, which a later check reads as a failure.
	$msbuild = @(& $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -find 'MSBuild\**\Bin\MSBuild.exe')[0]
	if (-not $msbuild) { throw 'Install the Desktop development with C++ workload.' }
	return $msbuild
}

function ConvertTo-ArgumentString([string[]]$Arguments) {
	$parts = foreach ($argument in $Arguments) {
		if ($argument -eq '') { '""'; continue }
		if ($argument -notmatch '[\s"]') { $argument; continue }
		$escaped = $argument -replace '(\\*)"', '$1$1\"'
		$escaped = $escaped -replace '(\\+)$', '$1$1'
		'"' + $escaped + '"'
	}
	return ($parts -join ' ')
}

# Runs a program, captures output, enforces a timeout and (for GUI programs) waits for the exit code. Returns an object with ExitCode and Output.
function Invoke-Program {
	param([string]$Program, [string[]]$Arguments = @(), [int]$TimeoutMs = 30000, [hashtable]$Environment = @{}, [string]$WorkingDirectory)
	$info = New-Object System.Diagnostics.ProcessStartInfo
	$info.FileName = $Program
	$info.Arguments = ConvertTo-ArgumentString $Arguments
	$info.UseShellExecute = $false
	$info.CreateNoWindow = $true
	$info.RedirectStandardOutput = $true
	$info.RedirectStandardError = $true
	if ($WorkingDirectory) { $info.WorkingDirectory = $WorkingDirectory }
	foreach ($key in $Environment.Keys) { $info.EnvironmentVariables[$key] = [string]$Environment[$key] }
	$process = New-Object System.Diagnostics.Process
	$process.StartInfo = $info
	try {
		if (-not $process.Start()) { throw "Cannot start $Program" }
		$stdout = $process.StandardOutput.ReadToEndAsync()
		$stderr = $process.StandardError.ReadToEndAsync()
		if (-not $process.WaitForExit($TimeoutMs)) {
			& taskkill.exe /T /F /PID $process.Id 2>&1 | Out-Null
			throw "Timed out after $TimeoutMs ms: $Program $($info.Arguments)"
		}
		$process.WaitForExit()
		return [pscustomobject]@{ ExitCode = $process.ExitCode; Output = ($stdout.GetAwaiter().GetResult() + $stderr.GetAwaiter().GetResult()) }
	} finally { $process.Dispose() }
}

function Write-Utf8File([string]$Path, [string]$Text) {
	$directory = Split-Path -Parent $Path
	if ($directory -and -not (Test-Path -LiteralPath $directory)) { New-Item -ItemType Directory -Path $directory -Force | Out-Null }
	[System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

function ConvertTo-Hex([byte[]]$Bytes) { return (($Bytes | ForEach-Object { $_.ToString('X2') }) -join '') }

function Get-RelativePathCompat([string]$Root, [string]$Path) {
	$base = [System.IO.Path]::GetFullPath($Root).TrimEnd('\') + '\'
	$full = [System.IO.Path]::GetFullPath($Path)
	if (-not $full.StartsWith($base, [System.StringComparison]::OrdinalIgnoreCase)) { throw "$Path is outside $Root" }
	return $full.Substring($base.Length)
}

# Writes `<sha256>  <name>` (lower case, two spaces), the form the in-app updater and `sha256sum -c` read.
function Write-Sha256File([string]$File) {
	$hash = (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash.ToLowerInvariant()
	$line = "$hash  $([System.IO.Path]::GetFileName($File))`n"
	Write-Utf8File "$File.sha256" $line
	return $hash
}

# A ZIP with forward-slash entry names (Compress-Archive in Windows PowerShell 5.1 writes backslashes).
function New-ZipArchive([string]$Destination, [string[]]$Paths) {
	Add-Type -AssemblyName System.IO.Compression
	Add-Type -AssemblyName System.IO.Compression.FileSystem
	if (Test-Path -LiteralPath $Destination) { Remove-Item -LiteralPath $Destination -Force }
	$archive = [System.IO.Compression.ZipFile]::Open($Destination, [System.IO.Compression.ZipArchiveMode]::Create)
	try {
		foreach ($path in $Paths) {
			$item = Get-Item -LiteralPath $path
			$base = Split-Path -Parent $item.FullName
			$files = if ($item.PSIsContainer) { Get-ChildItem -LiteralPath $item.FullName -Recurse -File } else { @($item) }
			foreach ($file in $files) {
				$name = (Get-RelativePathCompat $base $file.FullName).Replace('\', '/')
				[System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $file.FullName, $name, [System.IO.Compression.CompressionLevel]::Optimal) | Out-Null
			}
		}
	} finally { $archive.Dispose() }
}

# Stages the app payload the setup program embeds, then builds the setup program with the repository's own MSBuild.
# -DmVersion overrides the setup's version (updater fixtures only); -OutDirectory keeps fixture builds out of dist.
function Build-Setup {
	param([string]$Root, [string]$ExecutablePath, [string]$VerificationPath, [string]$OutDirectory, [string]$DmVersion)
	$payload = Join-Path $Root 'build\payload'
	if (Test-Path -LiteralPath $payload) { Remove-Item -LiteralPath $payload -Recurse -Force }
	New-Item -ItemType Directory -Path $payload -Force | Out-Null
	Copy-Item -LiteralPath $ExecutablePath -Destination (Join-Path $payload 'DisplayMind.exe')
	Copy-Item -LiteralPath (Join-Path $Root 'README.md') -Destination $payload
	Copy-Item -LiteralPath (Join-Path $Root 'THIRD-PARTY-NOTICES.txt') -Destination $payload
	Copy-Item -LiteralPath (Join-Path (Split-Path -Parent $Root) 'LICENSE') -Destination (Join-Path $payload 'LICENSE')
	if ($VerificationPath -and (Test-Path -LiteralPath $VerificationPath)) { Copy-Item -LiteralPath $VerificationPath -Destination (Join-Path $payload 'verification.json') }
	else { Write-Utf8File (Join-Path $payload 'verification.json') "{}`n" }
	$msbuild = Get-MSBuildPath
	if (-not $OutDirectory) { $OutDirectory = Join-Path $Root 'dist' }
	New-Item -ItemType Directory -Path $OutDirectory -Force | Out-Null
	$intermediate = Join-Path $Root ('build\Setup-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
	$arguments = @((Join-Path $Root 'DisplayMind.Setup.vcxproj'), '/nologo', '/verbosity:minimal', '/m:1', '/t:Rebuild', '/p:Configuration=Release', '/p:Platform=x64', ('/p:OutDir=' + $OutDirectory.TrimEnd('\') + '\'), ('/p:IntDir=' + $intermediate + '\'))
	if ($DmVersion) { $arguments += "/p:DmVersion=$DmVersion" }
	$lockPath = Join-Path $Root 'build.lock'
	$lock = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
	try {
		$result = Invoke-Program -Program $msbuild -Arguments $arguments -TimeoutMs 300000
		if ($result.ExitCode -ne 0) { throw "Setup build failed ($($result.ExitCode)).`n$($result.Output)" }
	} finally { $lock.Dispose(); if (Test-Path -LiteralPath $intermediate) { Remove-Item -LiteralPath $intermediate -Recurse -Force -ErrorAction SilentlyContinue } }
	return (Join-Path $OutDirectory 'DisplayMind-Setup.exe')
}

# Registry cleanup for tests that used the setup program's /TESTROOT redirect.
function Remove-SetupTestRegistry { Remove-Item -LiteralPath 'HKCU:\Software\DisplayMind-Test' -Recurse -Force -ErrorAction SilentlyContinue }

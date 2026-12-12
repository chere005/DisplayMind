. (Join-Path $PSScriptRoot 'common.ps1')
function Get-DisplayMindSourceHash([string]$Root) {
	$paths = @('src','tests','tools','Resources','DisplayMind.vcxproj','DisplayMind.Tests.vcxproj','DisplayMind.Setup.vcxproj','app.rc','app.manifest','setup.rc','setup.manifest','README.md','THIRD-PARTY-NOTICES.txt','SOURCE.json','AGENTS.md','.gitignore')
	$lines = foreach ($path in $paths) {
		$entry = Get-Item -LiteralPath (Join-Path $Root $path)
		$files = if ($entry.PSIsContainer) { Get-ChildItem -LiteralPath $entry.FullName -Recurse -File } else { @($entry) }
		foreach ($file in $files) {
			$relative = (Get-RelativePathCompat $Root $file.FullName).Replace('\','/')
			$relative + ':' + (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
		}
	}
	$lines += '../LICENSE:' + (Get-FileHash -LiteralPath (Join-Path (Split-Path -Parent $Root) 'LICENSE') -Algorithm SHA256).Hash
	$bytes = [System.Text.Encoding]::UTF8.GetBytes((($lines | Sort-Object) -join "`n"))
	$sha = [System.Security.Cryptography.SHA256]::Create()
	try { return ConvertTo-Hex ($sha.ComputeHash($bytes)) } finally { $sha.Dispose() }
}

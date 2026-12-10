# Test-only release feed on loopback for the updater end-to-end test (tools/test-update.ps1).
#   <Root>\releases.json                     served at /releases (or the status in <Root>\releases.status, e.g. "429 120")
#   <Root>\download\<tag>\<file>             served at /download/<tag>/<file>
# Requests are appended to <Root>\requests.log. Nothing here leaves the loopback interface.
param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][int]$Port)
$ErrorActionPreference = 'Stop'
$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://127.0.0.1:$Port/")
$listener.Start()
[System.IO.File]::WriteAllText((Join-Path $Root 'ready'), 'ready')
while ($listener.IsListening) {
	$context = $listener.GetContext()
	$request = $context.Request; $response = $context.Response
	try {
		$path = $request.Url.LocalPath
		Add-Content -LiteralPath (Join-Path $Root 'requests.log') -Value "$($request.HttpMethod) $path"
		$file = $null; $type = 'application/octet-stream'
		if ($path -eq '/releases') {
			$statusFile = Join-Path $Root 'releases.status'
			if (Test-Path -LiteralPath $statusFile) {
				$parts = (Get-Content -LiteralPath $statusFile -Raw).Trim().Split(' ')
				$response.StatusCode = [int]$parts[0]
				if ($parts.Count -gt 1) { $response.AddHeader('Retry-After', $parts[1]) }
				$response.Close(); continue
			}
			$file = Join-Path $Root 'releases.json'; $type = 'application/json'
		} elseif ($path.StartsWith('/download/') -and -not $path.Contains('..')) {
			$candidate = Join-Path $Root ($path.TrimStart('/').Replace('/', '\'))
			if (Test-Path -LiteralPath $candidate -PathType Leaf) { $file = $candidate }
		}
		if ($file) {
			$bytes = [System.IO.File]::ReadAllBytes($file)
			$response.ContentType = $type; $response.ContentLength64 = $bytes.Length
			$response.OutputStream.Write($bytes, 0, $bytes.Length)
		} else { $response.StatusCode = 404 }
		$response.Close()
	} catch { try { $response.Abort() } catch {} }
}

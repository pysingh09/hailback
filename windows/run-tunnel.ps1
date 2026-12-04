<#
  Optional: run a Cloudflare Tunnel to the dashboard (your public hostname -> http://127.0.0.1:7788).
  Windows version of run-tunnel.sh. Create the tunnel and its Access policy in Cloudflare first (docs/ACCESS.md);
  this only connects it. The token lives outside the repo and is passed by environment, so it never shows in
  the process list.  DASH_TUNNEL_TOKEN_FILE: token file (default ~\.config\hailback\tunnel.token)
  Install cloudflared:  winget install --id Cloudflare.cloudflared
#>
$ErrorActionPreference = "Stop"
$tokenFile = if ($env:DASH_TUNNEL_TOKEN_FILE) { $env:DASH_TUNNEL_TOKEN_FILE } else { Join-Path $HOME ".config\hailback\tunnel.token" }
if (-not (Test-Path $tokenFile)) { [Console]::Error.WriteLine("tunnel token not found: $tokenFile"); exit 1 }
$cf = (Get-Command cloudflared -ErrorAction SilentlyContinue).Source
foreach ($p in @("$env:ProgramFiles\cloudflared\cloudflared.exe", "${env:ProgramFiles(x86)}\cloudflared\cloudflared.exe",
                 "$env:LOCALAPPDATA\Microsoft\WinGet\Links\cloudflared.exe")) {
  if (-not $cf -and (Test-Path $p)) { $cf = $p }
}
if (-not $cf) { [Console]::Error.WriteLine("cloudflared not found (winget install --id Cloudflare.cloudflared)"); exit 1 }
$env:TUNNEL_TOKEN = (Get-Content -Raw $tokenFile).Trim()
& $cf tunnel --no-autoupdate run
exit $LASTEXITCODE

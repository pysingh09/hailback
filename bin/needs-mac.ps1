<#
  Windows version of bin/needs-mac: flag the current agent session as "Needs your computer": the step it's
  blocked on can only be done at the computer (a setting, a login, a permission prompt, plugging something in).
  The dashboard shows the flag on the phone and alerts you at the computer when you're back.
  The flag lapses as soon as you reply to the session.

  needs-mac "<what you need to do at the computer>" [session_id]
  needs-mac --clear [session_id]
  session_id defaults to $env:CLAUDE_CODE_SESSION_ID (Claude Code sets it); other agents pass theirs.
#>
$dir = if ($env:HAILBACK_FLAG_DIR) { $env:HAILBACK_FLAG_DIR } else { Join-Path $HOME ".claude\dashboard-flags" }
if ($args.Count -ge 1 -and $args[0] -eq "--clear") {
  $sid = if ($args.Count -ge 2) { $args[1] } else { $env:CLAUDE_CODE_SESSION_ID }
  if (-not $sid) { [Console]::Error.WriteLine("no session id"); exit 1 }
  Remove-Item -LiteralPath (Join-Path $dir "$sid.json") -ErrorAction SilentlyContinue
  "cleared"; exit 0
}
if ($args.Count -lt 1 -or -not $args[0]) { [Console]::Error.WriteLine('usage: needs-mac "<reason>" [session_id]'); exit 2 }
$reason = [string]$args[0]
if ($reason.Length -gt 300) { $reason = $reason.Substring(0, 300) }
$sid = if ($args.Count -ge 2) { [string]$args[1] } else { $env:CLAUDE_CODE_SESSION_ID }
if ($sid -notmatch '^[0-9a-f-]{36}$') { [Console]::Error.WriteLine("need a session id (set CLAUDE_CODE_SESSION_ID or pass it)"); exit 1 }
New-Item -ItemType Directory -Force -Path $dir | Out-Null
$ts = ([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) / 1000.0
$json = @{ reason = $reason; ts = $ts } | ConvertTo-Json -Compress
[IO.File]::WriteAllText((Join-Path $dir "$sid.json"), $json, (New-Object Text.UTF8Encoding($false)))
"flagged: needs your computer"

<#
.SYNOPSIS
  Starts Hailback in the background whenever you sign in to Windows, and restarts it if it stops.

.DESCRIPTION
  Registers a Task Scheduler task for your account ("Hailback") that runs windows\run-server.pyw with
  pythonw (no window). With -Tunnel it also registers "Hailback tunnel" (windows\run-tunnel.ps1).
  If Task Scheduler refuses, it falls back to a shortcut in your Startup folder.
  Log: %LOCALAPPDATA%\Hailback\hailback.log

.EXAMPLE
  .\windows\install-service.ps1              # install and start now
  .\windows\install-service.ps1 -Tunnel      # also keep the Cloudflare Tunnel running
  .\windows\install-service.ps1 -Port 7790   # another port
  .\windows\install-service.ps1 -Uninstall   # stop and remove
#>
param([switch]$Tunnel, [switch]$Uninstall, [int]$Port = 0, [switch]$NoStart)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$tasks = @("Hailback", "Hailback tunnel")
$startup = [Environment]::GetFolderPath("Startup")

function Remove-Hailback {
  foreach ($n in $tasks) {
    $t = Get-ScheduledTask -TaskName $n -ErrorAction SilentlyContinue
    if ($t) {
      Stop-ScheduledTask -TaskName $n -ErrorAction SilentlyContinue
      Unregister-ScheduledTask -TaskName $n -Confirm:$false
      Write-Output "removed task: $n"
    }
    $lnk = Join-Path $startup "$n.lnk"
    if (Test-Path $lnk) { Remove-Item $lnk; Write-Output "removed shortcut: $lnk" }
  }
  # stop a server started from this folder (by the task or the shortcut)
  Get-CimInstance Win32_Process -Filter "Name = 'pythonw.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like "*$root\windows\run-server.pyw*" } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue; Write-Output "stopped pid $($_.ProcessId)" }
}

if ($Uninstall) { Remove-Hailback; exit 0 }

# The real Python (not the Microsoft Store alias), then its pythonw.exe next to it.
$python = $null
foreach ($c in @("python", "py")) {
  if (Get-Command $c -ErrorAction SilentlyContinue) {
    $exe = & $c -c "import sys; print(sys.executable)" 2>$null
    if ($LASTEXITCODE -eq 0 -and $exe -and (Test-Path $exe)) { $python = $exe; break }
  }
}
if (-not $python) { throw "Python not found. Install it from https://www.python.org/downloads/ (tick 'Add python.exe to PATH')." }
$pythonw = Join-Path (Split-Path $python) "pythonw.exe"
if (-not (Test-Path $pythonw)) { $pythonw = $python }

$serverArgs = "`"$root\windows\run-server.pyw`"" + $(if ($Port) { " $Port" } else { "" })
$jobs = @(@{ Name = "Hailback"; Exe = $pythonw; Args = $serverArgs })
if ($Tunnel) {
  $jobs += @{ Name = "Hailback tunnel"; Exe = (Get-Command powershell.exe).Source
              Args = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$root\windows\run-tunnel.ps1`"" }
}

Remove-Hailback | Out-Null
$me = "$env:USERDOMAIN\$env:USERNAME"
foreach ($j in $jobs) {
  try {
    $action = New-ScheduledTaskAction -Execute $j.Exe -Argument $j.Args -WorkingDirectory $root
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $me
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
      -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
    $principal = New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskName $j.Name -Action $action -Trigger $trigger -Settings $settings -Principal $principal `
      -Description "Hailback: answer your terminal AI agents from your phone ($root)" | Out-Null
    Write-Output "task registered: $($j.Name)  ->  $($j.Exe) $($j.Args)"
    if (-not $NoStart) { Start-ScheduledTask -TaskName $j.Name }
  } catch {
    # Task Scheduler refused (policy or permissions): a Startup-folder shortcut does the same at sign-in
    $lnk = Join-Path $startup "$($j.Name).lnk"
    $s = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
    $s.TargetPath = $j.Exe; $s.Arguments = $j.Args; $s.WorkingDirectory = $root; $s.WindowStyle = 7
    $s.Save()
    Write-Output "Task Scheduler said: $($_.Exception.Message)"
    Write-Output "shortcut created instead (starts at sign-in, no automatic restart): $lnk"
    if (-not $NoStart) { Start-Process -FilePath $j.Exe -ArgumentList $j.Args -WorkingDirectory $root -WindowStyle Hidden }
  }
}
$p = if ($Port) { $Port } else { 7788 }
Write-Output "Hailback: http://127.0.0.1:$p   log: $env:LOCALAPPDATA\Hailback\hailback.log"

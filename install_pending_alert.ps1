<#
Create (or remove) the two scheduled tasks behind the pending-item notifications:

  "CandidateVoice Pending Alert"     runs notify_pending.ps1 every 10 minutes; each new
                                     pending item alerts once.
  "CandidateVoice Pending Reminder"  runs notify_pending.ps1 -Remind at logon and whenever you
                                     unlock the PC; one summary of everything still pending.

    powershell -ExecutionPolicy Bypass -File install_pending_alert.ps1              # install / update
    powershell -ExecutionPolicy Bypass -File install_pending_alert.ps1 -Uninstall   # remove both

Runs only while you're logged in (a notification needs a desktop to appear on). Won't wake a
sleeping PC; StartWhenAvailable makes it check as soon as the PC wakes instead. A check that
runs during Modern Standby still shows its notification on a dark screen, where it is easy to
miss; the unlock reminder is what catches those.
Launched through pythonw.exe + run_hidden.pyw so no window flashes up on each run. The
previous `conhost.exe --headless powershell.exe` launch still flashed a window on Windows 11.
#>
param([switch]$Uninstall, [int]$Minutes = 10)

$TaskName   = 'CandidateVoice Pending Alert'
$RemindName = 'CandidateVoice Pending Reminder'

if ($Uninstall) {
    foreach ($n in $TaskName, $RemindName) {
        if (Get-ScheduledTask -TaskName $n -ErrorAction SilentlyContinue) {
            Unregister-ScheduledTask -TaskName $n -Confirm:$false
            "Removed '$n'."
        }
    }
    return
}

$script = Join-Path $PSScriptRoot 'notify_pending.ps1'

# pythonw.exe has no console of its own; run_hidden.pyw starts PowerShell with CREATE_NO_WINDOW.
$pythonw = (Get-Command pythonw.exe -ErrorAction SilentlyContinue).Source
if (-not $pythonw) { $pythonw = 'C:\Python314\pythonw.exe' }
if (-not (Test-Path $pythonw)) { throw "pythonw.exe not found; install Python or edit this path." }
$launcher = Join-Path $PSScriptRoot 'run_hidden.pyw'
$user = "$env:USERDOMAIN\$env:USERNAME"

$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 2) -MultipleInstances IgnoreNew

$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited

# --- 10-minute check: one alert per new item --------------------------------------------------
$action = New-ScheduledTaskAction -Execute $pythonw `
    -Argument "`"$launcher`" `"$script`"" `
    -WorkingDirectory $PSScriptRoot

$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes $Minutes)

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings `
    -Principal $principal -Description "Windows notification when CandidateVoice has a new review or company note awaiting approval. See notify_pending.ps1." `
    -Force | Out-Null

# --- Logon / unlock reminder: summary of everything still pending ----------------------------
$remindAction = New-ScheduledTaskAction -Execute $pythonw `
    -Argument "`"$launcher`" `"$script`" -Remind" `
    -WorkingDirectory $PSScriptRoot

# New-ScheduledTaskTrigger has no unlock option, so build the session-state trigger directly.
# StateChange 8 = SessionUnlock. The short delay lets the desktop and network come back first.
$unlockClass = Get-CimClass -Namespace 'Root/Microsoft/Windows/TaskScheduler' -ClassName 'MSFT_TaskSessionStateChangeTrigger'
$unlock = New-CimInstance -CimClass $unlockClass -ClientOnly -Property @{ StateChange = 8; UserId = $user; Delay = 'PT20S'; Enabled = $true }

$logon = New-ScheduledTaskTrigger -AtLogOn -User $user
$logon.Delay = 'PT30S'

Register-ScheduledTask -TaskName $RemindName -Action $remindAction -Trigger @($logon, $unlock) -Settings $settings `
    -Principal $principal -Description "Reminder at logon/unlock listing every CandidateVoice item still awaiting approval. See notify_pending.ps1 -Remind." `
    -Force | Out-Null

"Installed '$TaskName' (every $Minutes minutes) and '$RemindName' (at logon and unlock)."

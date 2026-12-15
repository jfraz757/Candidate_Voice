<#
Show a Windows notification when there are pending reviews or company notes you haven't been
told about.

Run by the "CandidateVoice Pending Alert" scheduled task every 10 minutes (set up by
install_pending_alert.ps1). Each run makes two small requests to Supabase and exits.

Checks both queues the admin panel moderates: `submissions` (new reviews and edits) and
`company_comments` (company notes). Each pending item alerts once. The IDs already announced
are kept in backups/.notify_pending_state.json (backups/ is gitignored); approving or
rejecting an item drops it from that list. Clicking the notification opens the admin page at
http://localhost:8766/admin.html; if admin_server.py isn't running, this starts it first.

Reads SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY from .env, like backup_supabase.py and
admin_server.py. The anon key cannot read pending submissions (no anon SELECT policy) --
which is why the old anon-key check_pending_submissions.ps1 was replaced by this.

-Remind is run by the "CandidateVoice Pending Reminder" task when you log on or unlock the PC.
It shows one summary of everything still pending, including items already announced, and
stays silent if the queue is empty. It exists because the 10-minute run also fires while the PC
sits in Modern Standby with the screen off: the one-time alert lands on a dark screen, goes
quietly to the notification center, and expires there (this is how five reviews went unseen
on 2026-12-10).

Failures are appended to backups/notify_pending.log; nothing is shown on screen for them.

    powershell -ExecutionPolicy Bypass -File notify_pending.ps1          # normal run
    powershell -ExecutionPolicy Bypass -File notify_pending.ps1 -Remind  # summary of all pending
    powershell -ExecutionPolicy Bypass -File notify_pending.ps1 -Test    # show a sample notification
#>
param([switch]$Test, [switch]$Remind)

$ErrorActionPreference = 'Stop'

$BaseDir   = $PSScriptRoot
$EnvFile   = Join-Path $BaseDir '.env'
$DataDir   = Join-Path $BaseDir 'backups'
$StateFile = Join-Path $DataDir '.notify_pending_state.json'
$LogFile   = Join-Path $DataDir 'notify_pending.log'
$AdminUrl  = 'http://localhost:8766/admin.html'

# Windows PowerShell's registered app ID. Toasts need one; borrowing this avoids registering our own.
$AppId = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'

function Write-Log($msg) {
    if (-not (Test-Path $DataDir)) { New-Item -ItemType Directory -Path $DataDir | Out-Null }
    Add-Content -Path $LogFile -Value ("{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg) -Encoding utf8
}

function Get-EnvValue($name) {
    $line = Get-Content -Path $EnvFile -Encoding utf8 | Where-Object { $_ -match "^\s*$name\s*=" } | Select-Object -First 1
    if ($line) { return ($line -split '=', 2)[1].Trim().Trim('"').Trim("'") }
}

# The admin page holds no key and only works through admin_server.py, so make sure the
# launcher is up before pointing a notification at it.
function Get-LaunchTarget {
    try {
        Invoke-WebRequest -Uri $AdminUrl -Method Head -TimeoutSec 3 -UseBasicParsing | Out-Null
    } catch {
        $pythonw = (Get-Command pythonw -ErrorAction SilentlyContinue).Source
        if ($pythonw) {
            Start-Process -FilePath $pythonw -ArgumentList "`"$(Join-Path $BaseDir 'admin_server.py')`"" -WorkingDirectory $BaseDir -WindowStyle Hidden
        } else {
            Write-Log 'pythonw not found on PATH; run admin_server.py so the admin page link works'
        }
    }
    return $AdminUrl
}

function Show-Toast($title, $body) {
    [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
    [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null

    # Employer names are submitter-controlled text, so they must be XML-escaped.
    $t = [System.Security.SecurityElement]::Escape($title)
    $b = [System.Security.SecurityElement]::Escape($body)
    $launch = [System.Security.SecurityElement]::Escape((Get-LaunchTarget))

    $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
    $xml.LoadXml(@"
<toast activationType="protocol" launch="$launch" scenario="reminder">
  <visual><binding template="ToastGeneric"><text>$t</text><text>$b</text></binding></visual>
  <actions>
    <action content="Open admin page" activationType="protocol" arguments="$launch"/>
    <action content="Dismiss" activationType="system" arguments="dismiss"/>
  </actions>
</toast>
"@)
    $toast = New-Object Windows.UI.Notifications.ToastNotification $xml
    [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($AppId).Show($toast)
}

try {
    if ($Test) {
        Show-Toast 'New review: TEST Employer' 'This is a test notification. Click to open the admin page.'
        return
    }

    if (-not (Test-Path $EnvFile)) { throw ".env not found at $EnvFile" }
    $url = (Get-EnvValue 'SUPABASE_URL')
    $key = Get-EnvValue 'SUPABASE_SERVICE_ROLE_KEY'
    if (-not $url -or -not $key) { throw 'Could not read SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY from .env' }
    $url = $url.TrimEnd('/')

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $headers = @{ apikey = $key; Authorization = "Bearer $key" }

    # PowerShell 5.1's Invoke-RestMethod hands back a JSON array as ONE object, so an empty
    # result wrapped in @() becomes a one-item list holding an empty array -- which reads as a
    # nameless pending item. Piping through ForEach-Object unrolls it properly.
    # PowerShell's default User-Agent starts with "Mozilla/5.0", which Supabase treats as a
    # browser and answers with 401 for an sb_secret_ key.
    $subs = @(Invoke-RestMethod -TimeoutSec 30 -Headers $headers -UserAgent 'CandidateVoice-notify' `
        -Uri "$url/rest/v1/submissions?status=eq.pending&select=id,employer_name,update_notes&order=created_at.asc" |
        ForEach-Object { $_ })
    $comments = @(Invoke-RestMethod -TimeoutSec 30 -Headers $headers -UserAgent 'CandidateVoice-notify' `
        -Uri "$url/rest/v1/company_comments?status=eq.pending&select=id,employer_name&order=created_at.asc" |
        ForEach-Object { $_ })

    # IDs are per-table, so prefix them to keep a submission and a comment with the same id apart.
    # Same edit test admin.html uses (isEdit).
    $pending = @(
        $subs | ForEach-Object {
            $kind = if ($_.update_notes -and $_.update_notes.StartsWith('Update to review ID')) { 'review edit' } else { 'review' }
            [pscustomobject]@{ key = "s$($_.id)"; name = $_.employer_name; kind = $kind }
        }
        $comments | ForEach-Object { [pscustomobject]@{ key = "c$($_.id)"; name = $_.employer_name; kind = 'company note' } }
    )

    $announced = @()
    if (Test-Path $StateFile) { $announced = @((Get-Content $StateFile -Raw | ConvertFrom-Json).announced | Where-Object { $_ -ne $null }) }

    $fresh = @($pending | Where-Object { $announced -notcontains $_.key })

    if ($Remind) {
        # Everything still pending, announced or not. Marking it all announced below keeps the
        # next 10-minute run from repeating what this one just said.
        if ($pending.Count -gt 0) {
            $names = ($pending | ForEach-Object { if ($_.name) { $_.name } else { '(no name)' } }) -join ', '
            $title = if ($pending.Count -eq 1) { "Still pending: 1 $($pending[0].kind)" } else { "Still pending: $($pending.Count) submissions" }
            Show-Toast $title "$names`nClick to review."
        }
    }
    elseif ($fresh.Count -gt 0) {
        $names = ($fresh | ForEach-Object { if ($_.name) { $_.name } else { '(no name)' } }) -join ', '
        if ($fresh.Count -eq 1) {
            $title = "New $($fresh[0].kind): $names"
            $body  = "$($pending.Count) pending in total. Click to review."
        } else {
            $title = "$($fresh.Count) new submissions"
            $body  = "$names`n$($pending.Count) pending in total. Click to review."
        }
        Show-Toast $title $body
    }

    # Keep only keys that are still pending, so the file never grows and a resolved item is forgotten.
    if (-not (Test-Path $DataDir)) { New-Item -ItemType Directory -Path $DataDir | Out-Null }
    ConvertTo-Json -InputObject @{ announced = @($pending | ForEach-Object { $_.key }) } | Set-Content -Path $StateFile -Encoding utf8
}
catch {
    Write-Log "ERROR: $($_.Exception.Message)"
    exit 1
}

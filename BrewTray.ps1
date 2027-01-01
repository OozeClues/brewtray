#requires -Version 5.1
<#
.SYNOPSIS
    BrewTray v0.1.0 - a system-tray companion for ComfyUI.
.DESCRIPTION
    Zero-dependency tray tool: latches onto a running ComfyUI server (default
    port or a custom one), watches the job queue, shows completion popups with
    the finished image, and offers server controls (flush cache, clear queue,
    interrupt, stop) from the tray menu. Every notification behavior is a
    toggle in settings.json and persists across restarts.
.NOTES
    Requires Windows PowerShell 5.1 (built into Windows). ARM64/x64 native.
    Launch hidden via BrewTray.vbs, or BrewTray.bat to debug with a console.
    MIT (c) OozeClues
#>
param(
    [string]$ConfigDir = $PSScriptRoot,
    [string]$ServerUrl = "",
    [switch]$SelfTest
)

# ---------- STA guard (WinForms requires an STA thread) ----------
if ([System.Threading.Thread]::CurrentThread.ApartmentState -ne [System.Threading.ApartmentState]::STA) {
    Start-Process powershell -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden',
        '-File', "`"$PSCommandPath`""
    ) -WindowStyle Hidden
    exit 0
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName Microsoft.VisualBasic
[System.Windows.Forms.Application]::EnableVisualStyles()

# ---------- single instance ----------
$script:Mutex = New-Object System.Threading.Mutex($false, "Local\BrewTray_SingleInstance_v1")
if (-not $SelfTest -and -not $script:Mutex.WaitOne(0)) { exit 0 }

# ---------- settings ----------
$script:ConfigDir = $ConfigDir
$script:SettingsPath = Join-Path $ConfigDir "settings.json"

function Get-DefaultSettings {
    return [ordered]@{
        server = [ordered]@{
            url          = "http://127.0.0.1:8188"
            comfyRoot    = ""
            startCommand = ""
            pythonPath   = ""
            startScript  = ""
        }
        notifications = [ordered]@{
            completionPopup    = $true
            completionBalloon  = $true
            errorNotifications = $true
            popupSeconds       = 5
            mode               = "toast"
        }
        appearance = [ordered]@{
            popupPosition    = "bottom-right"
            jobWindowBounds  = $null
        }
        progress = [ordered]@{
            jobWindow = $true
        }
    }
}

function Load-Settings {
    $s = Get-DefaultSettings
    if ($script:ServerUrl) { $s.server.url = $script:ServerUrl }
    if (Test-Path $script:SettingsPath) {
        try {
            $f = Get-Content $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($sec in @('server', 'notifications', 'appearance', 'progress')) {
                $prop = $f.PSObject.Properties[$sec]
                if ($prop) {
                    foreach ($k in @($s[$sec].Keys)) {
                        $kp = $prop.Value.PSObject.Properties[$k]
                        if ($kp) { $s[$sec][$k] = $kp.Value }
                    }
                }
            }
        } catch { }
    } else {
        try { $s | ConvertTo-Json -Depth 8 | Set-Content -Path $script:SettingsPath -Encoding UTF8 } catch { }
    }
    return $s
}

function Save-Settings {
    try { $script:Settings | ConvertTo-Json -Depth 8 | Set-Content -Path $script:SettingsPath -Encoding UTF8 } catch { }
}

$script:Settings = Load-Settings

function Write-Log($msg) {
    try {
        $logPath = Join-Path $script:ConfigDir "brewtray.log"
        if ((Test-Path $logPath) -and ((Get-Item $logPath).Length -gt 1MB)) { Remove-Item $logPath -Force }
        Add-Content -Path $logPath -Value ("{0} {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg) -Encoding UTF8
    } catch { }
}
Write-Log "start v0.1.0 | config=$script:ConfigDir | server=$($script:Settings.server.url)"

# ---------- HTTP helpers ----------
function Get-Json($url) {
    try { return Invoke-RestMethod -Uri $url -Method Get -TimeoutSec 5 -ErrorAction Stop }
    catch { return $null }
}
function Post-Json($url, $body) {
    try {
        if ($body) { Invoke-RestMethod -Uri $url -Method Post -Body $body -ContentType 'application/json' -TimeoutSec 5 -ErrorAction Stop | Out-Null }
        else       { Invoke-RestMethod -Uri $url -Method Post -TimeoutSec 5 -ErrorAction Stop | Out-Null }
        return $true
    } catch { return $false }
}
function Test-Server($u) { return ($null -ne (Get-Json "$u/queue")) }

# ---------- tray visuals ----------
function Show-Balloon($msg, [string]$kind = 'Info') {
    if (-not $script:Tray) { return }
    $icon = [System.Windows.Forms.ToolTipIcon]::Info
    if ($kind -eq 'Warning') { $icon = [System.Windows.Forms.ToolTipIcon]::Warning }
    try { $script:Tray.ShowBalloonTip(2500, 'BrewTray', $msg, $icon) } catch { }
}

function Set-Tooltip($text) {
    if (-not $script:Tray) { return }
    $script:Tray.Text = $text.Substring(0, [Math]::Min(63, $text.Length))
}

function New-TrayIcon([bool]$online) {
    $bmp = New-Object System.Drawing.Bitmap(32, 32)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.Clear([System.Drawing.Color]::Transparent)
    if ($online) {
        $bg  = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 58, 38, 28))
        $dot = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 224, 168, 78))
    } else {
        $bg  = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 96, 96, 96))
        $dot = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 190, 190, 190))
    }
    $g.FillEllipse($bg, 1, 1, 30, 30)
    $g.FillEllipse($dot, 7, 21, 5, 5)
    $g.FillEllipse($dot, 14, 16, 6, 6)
    $g.FillEllipse($dot, 22, 9, 8, 8)
    $g.Dispose(); $bg.Dispose(); $dot.Dispose()
    $ico = [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
    $bmp.Dispose()
    return $ico
}

# ---------- server state ----------
$script:ServerUrl = $script:Settings.server.url
$script:Online = $false
$script:SeededHistory = $false
$script:SeenHistory = @{}
$script:RunningIds = @{}
$script:PendingIds = @()
$script:PendingPrev = @()
$script:RecentJobs = @()
$script:JobPaths = @{}
$script:JobWin = $null
$script:JobList = $null
$script:JobStatsLabel = $null
$script:PopupForm = $null
$script:PopupImgFile = $null
$script:PopupExpiresAt = $null
$script:MiJobWin = $null
$script:JobMoveDirty = $false
function Load-TrayIcon($state, $fallbackOnline) {
    $p = Join-Path $script:ConfigDir "icons\$state.png"
    if (Test-Path $p) {
        try {
            $bmp = New-Object System.Drawing.Bitmap($p)
            $ico = [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
            $bmp.Dispose()
            return $ico
        } catch {
            Write-Log "icon: load failed for $state"
        }
    }
    return New-TrayIcon $fallbackOnline
}

$script:IconOffline = Load-TrayIcon 'offline' $false
$script:IconOnline = Load-TrayIcon 'online' $true
$script:IconBusy = Load-TrayIcon 'busy' $true
$script:DesiredIcon = $null
$script:AppliedIcon = $null

function Resolve-ServerUrl {
    $configured = [string]$script:Settings.server.url
    if (Test-Server $configured) { $script:ServerUrl = $configured; Write-Log "resolve: configured server OK ($configured)"; return $true }
    $def = 'http://127.0.0.1:8188'
    if ($configured -ne $def -and (Test-Server $def)) {
        $script:ServerUrl = $def
        Write-Log "resolve: configured dead, latched to default ($def)"
        Show-Balloon "Configured server not responding - latched to default port 8188."
        return $true
    }
    Write-Log "resolve: no server responding (configured=$configured)"
    return $false
}

# ---------- completion popup ----------
function Show-Popup($imgFile, $label, $sub, $extra) {
    if ($script:PopupForm -and -not $script:PopupForm.IsDisposed) { $script:PopupForm.Close() }
    $form = New-Object System.Windows.Forms.Form
    $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
    $form.TopMost = $true
    $form.ShowInTaskbar = $false
    $form.BackColor = [System.Drawing.Color]::FromArgb(255, 32, 32, 36)
    $w = 340; $h = 400
    $wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $pos = [string]$script:Settings.appearance.popupPosition
    $x = $wa.Right - $w - 16; $y = $wa.Bottom - $h - 16
    if ($pos -eq 'top-right')    { $x = $wa.Right - $w - 16; $y = $wa.Top + 16 }
    elseif ($pos -eq 'top-left') { $x = $wa.Left + 16;       $y = $wa.Top + 16 }
    elseif ($pos -eq 'bottom-left') { $x = $wa.Left + 16;    $y = $wa.Bottom - $h - 16 }
    $form.Location = New-Object System.Drawing.Point([int]$x, [int]$y)
    $form.Size = New-Object System.Drawing.Size($w, $h)

    $pb = New-Object System.Windows.Forms.PictureBox
    $pb.Location = New-Object System.Drawing.Point(10, 10)
    $pb.Size = New-Object System.Drawing.Size(($w - 20), 280)
    $pb.SizeMode = [System.Windows.Forms.PictureBoxSizeMode]::Zoom
    try {
        $bytes = [System.IO.File]::ReadAllBytes($imgFile)
        $ms = New-Object System.IO.MemoryStream(,$bytes)
        $pb.Image = [System.Drawing.Image]::FromStream($ms)
    } catch { }
    $form.Controls.Add($pb)

    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Location = New-Object System.Drawing.Point(10, 294)
    $lbl.Size = New-Object System.Drawing.Size(($w - 20), 40)
    $lbl.ForeColor = [System.Drawing.Color]::FromArgb(255, 235, 235, 235)
    $lbl.Font = New-Object System.Drawing.Font('Segoe UI', 9.5, [System.Drawing.FontStyle]::Bold)
    $lbl.Text = "$label`n$sub $extra"
    $form.Controls.Add($lbl)

    $btnView = New-Object System.Windows.Forms.Button
    $btnView.Text = 'View'
    $btnView.Location = New-Object System.Drawing.Point(10, 362)
    $btnView.Size = New-Object System.Drawing.Size(100, 30)
    $btnView.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $btnView.BackColor = [System.Drawing.Color]::FromArgb(255, 60, 60, 66)
    $btnView.ForeColor = [System.Drawing.Color]::FromArgb(255, 235, 235, 235)
    $btnView.add_Click({ Start-Process $script:PopupImgFile })
    $form.Controls.Add($btnView)

    $btnFolder = New-Object System.Windows.Forms.Button
    $btnFolder.Text = 'Folder'
    $btnFolder.Location = New-Object System.Drawing.Point(118, 362)
    $btnFolder.Size = New-Object System.Drawing.Size(100, 30)
    $btnFolder.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $btnFolder.BackColor = [System.Drawing.Color]::FromArgb(255, 60, 60, 66)
    $btnFolder.ForeColor = [System.Drawing.Color]::FromArgb(255, 235, 235, 235)
    $btnFolder.add_Click({
        $dir = $null
        $root = [string]$script:Settings.server.comfyRoot
        if ($root) {
            $cand = Join-Path $root "ComfyUI\output\$sub"
            if (Test-Path $cand) { $dir = $cand }
        }
        if (-not $dir) { $dir = Split-Path $script:PopupImgFile }
        Start-Process explorer.exe $dir
    })
    $form.Controls.Add($btnFolder)

    $hint = New-Object System.Windows.Forms.Label
    $hint.Location = New-Object System.Drawing.Point(10, 336)
    $hint.Size = New-Object System.Drawing.Size(($w - 20), 22)
    $hint.ForeColor = [System.Drawing.Color]::FromArgb(255, 210, 210, 210)
    $hint.Font = New-Object System.Drawing.Font('Segoe UI', 9, [System.Drawing.FontStyle]::Bold)
    $hint.Text = 'Click elsewhere to dismiss'
    $form.Controls.Add($hint)

    $dismiss = { if ($script:PopupForm -and -not $script:PopupForm.IsDisposed) { $script:PopupForm.Close() } }
    $form.add_Click($dismiss)
    $pb.add_Click($dismiss)
    $lbl.add_Click($dismiss)
    $hint.add_Click($dismiss)

    $form.add_FormClosed({
        if ($script:PopupImgFile) { Remove-Item $script:PopupImgFile -Force -ErrorAction SilentlyContinue }
        $script:PopupImgFile = $null
        $script:PopupForm = $null
        $script:PopupExpiresAt = $null
        $form.Dispose()
    })

    $script:PopupForm = $form
    $script:PopupImgFile = $imgFile
    $secs = [int]$script:Settings.notifications.popupSeconds
    $script:PopupExpiresAt = $(if ($secs -gt 0) { (Get-Date).AddSeconds($secs) } else { $null })
    $form.Show()
}

# ---------- Windows toast notifications ----------
function Show-CompletionToast($title, $body, $imgFile, $folderDir) {
    try {
        [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
        [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
        $imgXml = ''
        $viewArg = ''
        if ($imgFile -and (Test-Path $imgFile)) {
            $fwd = ($imgFile -replace '\\', '/') -replace ' ', '%20'
            $imgXml = "<image placement=`"inline`" src=`"file:///$fwd`" />"
            $viewArg = "brewtray://view?img=$fwd"
        }
        $folderArg = ''
        if ($folderDir) {
            $folderArg = 'brewtray://folder?dir=' + (($folderDir -replace '\\', '/') -replace ' ', '%20')
        }
        $actions = ''
        if ($viewArg) { $actions += "<action content=`"View image`" arguments=`"$viewArg`" />" }
        if ($folderArg) { $actions += "<action content=`"Open folder`" arguments=`"$folderArg`" />" }
        $xmlText = "<toast duration=`"long`"><visual><binding template=`"ToastGeneric`">$imgXml" +
            "<text>$([System.Security.SecurityElement]::Escape($title))</text>" +
            "<text>$([System.Security.SecurityElement]::Escape($body))</text>" +
            "</binding></visual><actions>$actions</actions></toast>"
        $xml = New-Object Windows.Data.Xml.Dom.XmlDocument
        $xml.LoadXml($xmlText)
        $toast = New-Object Windows.UI.Notifications.ToastNotification($xml)
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('BrewTray').Show($toast)
        Write-Log "toast: shown ($title)"
        return $true
    } catch {
        Write-Log "toast: failed - $($_.Exception.Message)"
        return $false
    }
}

function Register-ToastProtocol {
    try {
        $base = 'HKCU:\Software\Classes\brewtray'
        if (-not (Test-Path $base)) { New-Item -Path $base -Force | Out-Null }
        Set-ItemProperty -Path $base -Name '(Default)' -Value 'URL:BrewTray notification action'
        Set-ItemProperty -Path $base -Name 'URL Protocol' -Value ''
        $cmdKey = "$base\shell\open\command"
        if (-not (Test-Path $cmdKey)) { New-Item -Path $cmdKey -Force | Out-Null }
        Set-ItemProperty -Path $cmdKey -Name '(Default)' -Value ('"wscript.exe" "' + $script:ConfigDir + '\toast_handler.vbs" "%1"')
        Write-Log 'toast protocol: registered'
    } catch {
        Write-Log "toast protocol: register failed - $($_.Exception.Message)"
    }
}

# ---------- job completion handling ----------
function Handle-Finished($id) {
    $h = Get-Json "$($script:ServerUrl)/history/$id"
    if ($null -eq $h) { return }
    $prop = $h.PSObject.Properties[$id]
    if (-not $prop) { return }
    $entry = $prop.Value
    $status = $null
    if ($entry.status) { $status = $entry.status.status_str }
    if ($status -eq 'error') {
        if ($script:Settings.notifications.errorNotifications) {
            Show-Balloon "Job failed - check the ComfyUI log." 'Warning'
        }
        return
    }
    Write-Log "finished: id=$id status=$status"
    if ($status -ne 'success') { return }

    $imgs = @()
    if ($entry.outputs) {
        foreach ($op in $entry.outputs.PSObject.Properties) {
            $val = $op.Value
            if ($val -and $val.PSObject.Properties['images']) {
                foreach ($i in @($val.images)) { if ($i -and $i.PSObject.Properties['filename']) { $imgs += $i } }
            } elseif ($val -and $val.PSObject.Properties['filename']) {
                $imgs += $val
            } elseif ($val) {
                foreach ($i in @($val)) { if ($i -and $i.PSObject.Properties['filename']) { $imgs += $i } }
            }
        }
    }
    if ($imgs.Count -eq 0) { return }

    $prefix = $null
    try {
        foreach ($np in $entry.prompt.PSObject.Properties) {
            $inp = $np.Value.inputs
            if ($inp -and $inp.PSObject.Properties['filename_prefix']) { $prefix = $inp.filename_prefix; break }
        }
    } catch { }
    $label = 'Generation complete'
    $sub = ''
    if ($prefix) {
        $parts = @($prefix -split '/')
        if ($parts.Count -ge 2) {
            $label = [string]$parts[-1]
            $sub = ($parts[0..($parts.Count - 2)] -join '/')
        } else { $label = [string]$parts[0] }
    }
    $extra = ''
    if ($imgs.Count -gt 1) { $extra = "(+$($imgs.Count - 1) more)" }

    $first = $imgs[0]
    $viewUrl = "$($script:ServerUrl)/view?filename=$([uri]::EscapeDataString([string]$first.filename))&subfolder=$([uri]::EscapeDataString([string]$first.subfolder))&type=$([uri]::EscapeDataString([string]$first.type))"
    $tmp = Join-Path $env:TEMP "brewtray_$id.jpg"
    try { Invoke-WebRequest -Uri $viewUrl -OutFile $tmp -TimeoutSec 10 } catch { $tmp = $null }

    Add-RecentJob $id 'success' "$label $sub".Trim()
    $script:JobPaths[$id] = $viewUrl
    Write-Log "finished: imgs=$($imgs.Count) label='$label' sub='$sub' tmp=$tmp"
    if ([string]$script:Settings.notifications.mode -eq 'toast') {
        $folder = $null
        $root = [string]$script:Settings.server.comfyRoot
        if ($root) {
            $cand = Join-Path $root "ComfyUI\output\$sub"
            if (Test-Path $cand) { $folder = $cand }
        }
        if (-not $folder -and $tmp) { $folder = Split-Path $tmp }
        $shown = Show-CompletionToast 'BrewTray - generation complete' "$label $sub $extra".Trim() $tmp $folder
        if ($shown) {
            Write-Log 'finished: toast shown'
        } else {
            Write-Log 'finished: toast failed - falling back to card/balloon'
            if ($script:Settings.notifications.completionBalloon) {
                Show-Balloon "Done: $label $sub $extra"
                Write-Log 'finished: balloon fallback shown'
            }
            if ($script:Settings.notifications.completionPopup -and $tmp -and (Test-Path $tmp)) {
                Show-Popup $tmp $label $sub $extra
                Write-Log 'finished: popup fallback shown'
            }
        }
    } else {
        if ($script:Settings.notifications.completionBalloon) {
            Show-Balloon "Done: $label $sub $extra"
            Write-Log "finished: balloon shown"
        }
        if ($script:Settings.notifications.completionPopup -and $tmp -and (Test-Path $tmp)) {
            Show-Popup $tmp $label $sub $extra
            Write-Log "finished: popup shown"
        } else {
            Write-Log "finished: popup skipped (enabled=$($script:Settings.notifications.completionPopup) tmp-ok=$([bool]($tmp -and (Test-Path $tmp))))"
        }
    }
}

# ---------- queue polling ----------
function Invoke-Poll {
    # Completion detection is driven by /history (new entries), because ComfyUI
    # v0.50's /queue no longer lists currently-running jobs. /queue is only used
    # for the pending-count tooltip.
    $h = Get-Json "$($script:ServerUrl)/history?max_items=5"
    if ($null -eq $h) {
        $def = 'http://127.0.0.1:8188'
        if ($script:ServerUrl -ne $def) {
            $hd = Get-Json "$def/history?max_items=5"
            if ($null -ne $hd) {
                $script:ServerUrl = $def
                Show-Balloon "Reconnected to ComfyUI on default port 8188."
                $h = $hd
            }
        }
    }
    if ($null -eq $h) {
        if ($script:Online) {
            $script:Online = $false
            Set-TrayIcon 'offline'
            Set-Tooltip 'ComfyUI offline'
            Write-Log "poll: server offline"
        }
        return
    }
    if (-not $script:Online) {
        $script:Online = $true
        Set-TrayIcon 'online'
        Write-Log "poll: server online ($($script:ServerUrl))"
    }
    if (-not $script:SeededHistory) {
        foreach ($p in $h.PSObject.Properties) { $script:SeenHistory[$p.Name] = $true }
        $script:SeededHistory = $true
        Write-Log "poll: seeded history with $($script:SeenHistory.Count) entries"
        return
    }
    foreach ($p in $h.PSObject.Properties) {
        $id = $p.Name
        if ($script:SeenHistory.ContainsKey($id)) { continue }
        $script:SeenHistory[$id] = $true
        $script:RunningIds.Remove($id) | Out-Null
        $script:RunningStep.Remove($id) | Out-Null
        $status = $null
        if ($p.Value.status) { $status = [string]$p.Value.status.status_str }
        if ($status -eq 'success' -or $status -eq 'error') {
            Write-Log "poll: new history entry id=$id status=$status"
            Handle-Finished $id
        } else {
            Add-RecentJob $id $status ''
        }
    }
    if ($script:SeenHistory.Count -gt 60) {
        $keep = @($h.PSObject.Properties.Name)
        foreach ($k in @($script:SeenHistory.Keys)) {
            if ($keep -notcontains $k) { $script:SeenHistory.Remove($k) }
        }
    }
    $script:PendingPrev = $script:PendingIds
    $script:PendingIds = @()
    $q = Get-Json "$($script:ServerUrl)/queue"
    if ($q -and $q.queue_pending) {
        foreach ($e in @($q.queue_pending)) { if ($e -and $e.Count -ge 2 -and $e[1]) { $script:PendingIds += [string]$e[1] } }
    }
    # Running inference: ComfyUI v0.50 neither lists running jobs in /queue nor
    # broadcasts execution events to non-submitting clients, so a job that left
    # the pending queue before landing in history is (inferred) running.
    foreach ($id in @($script:PendingPrev)) {
        if ($script:PendingIds -notcontains $id -and -not $script:SeenHistory.ContainsKey($id)) {
            $script:RunningIds[$id] = $true
        }
    }
    if ($script:RunningIds.Count -gt 0 -or $script:PendingIds.Count -gt 0) {
        Write-Log "state: pending=$($script:PendingIds.Count) running=$($script:RunningIds.Count)"
    }
    Update-TrayState
    Update-JobWindow
    if ($script:PopupForm -and -not $script:PopupForm.IsDisposed -and $script:PopupForm.Visible -and $script:PopupExpiresAt -and (Get-Date) -ge $script:PopupExpiresAt) {
        Write-Log "popup: auto-dismissed after $($script:Settings.notifications.popupSeconds)s"
        $script:PopupForm.Close()
    }
    Update-JobStats
}

function Apply-TrayIcon {
    if (-not $script:Tray) { return }
    $state = $script:DesiredIcon
    if ($null -eq $state -or $script:AppliedIcon -eq $state) { return }
    $script:AppliedIcon = $state
    $ico = switch ($state) {
        'offline' { $script:IconOffline }
        'busy'    { $script:IconBusy }
        default   { $script:IconOnline }
    }
    $script:Tray.Icon = $ico
    Write-Log "icon: $state"
}

function Set-TrayIcon($state) {
    $script:DesiredIcon = $state
    Apply-TrayIcon
}

function Update-TrayIcon {
    $desired = 'offline'
    if ($script:Online) {
        $desired = 'online'
        if ($script:RunningIds.Count -gt 0 -or $script:PendingIds.Count -gt 0) { $desired = 'busy' }
    }
    Set-TrayIcon $desired
}

function Update-TrayState {
    Update-TrayIcon
    if (-not $script:Tray) { return }
    $port = ([Uri]$script:ServerUrl).Port
    $r = $script:RunningIds.Count
    $p = $script:PendingIds.Count
    if ($r -gt 0 -or $p -gt 0) {
        Set-Tooltip "BrewTray - port $port - $p pending, $r running"
    } else {
        Set-Tooltip "BrewTray - port $port - idle"
    }
}

function Update-JobStats {
    if (-not $script:JobStatsLabel) { return }
    if (-not $script:JobWin -or $script:JobWin.IsDisposed -or -not $script:JobWin.Visible) { return }
    $s = Get-Json "$($script:ServerUrl)/system_stats"
    if (-not $s) { $script:JobStatsLabel.Text = 'memory: server offline'; return }
    $ramF = [math]::Round($s.system.ram_free / 1GB, 1)
    $ramT = [math]::Round($s.system.ram_total / 1GB, 1)
    $vramF = [math]::Round($s.devices[0].vram_free / 1GB, 1)
    $vramT = [math]::Round($s.devices[0].vram_total / 1GB, 1)
    $script:JobStatsLabel.Text = "VRAM free $vramF / $vramT GB   ·   RAM free $ramF / $ramT GB"
}

function Invoke-FlushCache {
    if (Post-Json "$($script:ServerUrl)/free" '{"unload_models": true, "free_memory": true}') {
        Show-Balloon 'Model cache flushed.'
        Write-Log 'cache: flushed'
    } else {
        Show-Balloon 'Flush failed - is the server running?' 'Warning'
    }
}

function Add-RecentJob($id, $status, $label) {
    $j = @{ id = $id; status = [string]$status; label = [string]$label; when = (Get-Date -Format 'HH:mm:ss') }
    $script:RecentJobs = @($j) + @($script:RecentJobs)
    if ($script:RecentJobs.Count -gt 30) { $script:RecentJobs = @($script:RecentJobs[0..29]) }
}

# ---------- job window (v0.2) ----------
function New-JobWindowForm {
    $f = New-Object System.Windows.Forms.Form
    $f.Text = 'BrewTray - job queue'
    $f.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::Sizable
    $f.MinimizeBox = $false
    $f.MaximizeBox = $false
    $f.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
    $f.TopMost = $true
    $f.ShowInTaskbar = $false
    $f.BackColor = [System.Drawing.Color]::FromArgb(255, 32, 32, 36)
    $f.ClientSize = New-Object System.Drawing.Size(560, 332)
    $b = $script:Settings.appearance.jobWindowBounds
    if ($b -and $b.Width -and $b.Height) {
        $f.Location = New-Object System.Drawing.Point([int]$b.X, [int]$b.Y)
        $f.Size = New-Object System.Drawing.Size([int]$b.Width, [int]$b.Height)
    } else {
        $wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
        $f.Location = New-Object System.Drawing.Point(($wa.Right - 580), ($wa.Top + 40))
    }
    $lv = New-Object System.Windows.Forms.ListView
    $lv.View = [System.Windows.Forms.View]::Details
    $lv.FullRowSelect = $true
    $lv.HideSelection = $false
    $lv.Location = New-Object System.Drawing.Point(8, 8)
    $lv.Size = New-Object System.Drawing.Size(544, 284)
    $lv.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $lv.BackColor = [System.Drawing.Color]::FromArgb(255, 32, 32, 36)
    $lv.ForeColor = [System.Drawing.Color]::FromArgb(255, 225, 225, 225)
    [void]$lv.Columns.Add('Status', 90)
    [void]$lv.Columns.Add('Job', 200)
    [void]$lv.Columns.Add('Progress', 90)
    [void]$lv.Columns.Add('Finished', 130)
    $f.Controls.Add($lv)
    $script:JobList = $lv
    $statsLbl = New-Object System.Windows.Forms.Label
    $statsLbl.Location = New-Object System.Drawing.Point(12, 298)
    $statsLbl.Size = New-Object System.Drawing.Size(430, 30)
    $statsLbl.ForeColor = [System.Drawing.Color]::FromArgb(255, 200, 200, 200)
    $statsLbl.Font = New-Object System.Drawing.Font('Segoe UI', 8.5)
    $statsLbl.Text = 'memory: —'
    $statsLbl.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left
    $f.Controls.Add($statsLbl)
    $script:JobStatsLabel = $statsLbl
    $btnClear = New-Object System.Windows.Forms.Button
    $btnClear.Text = 'Clear cache'
    $btnClear.Location = New-Object System.Drawing.Point(452, 296)
    $btnClear.Size = New-Object System.Drawing.Size(96, 28)
    $btnClear.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $btnClear.BackColor = [System.Drawing.Color]::FromArgb(255, 60, 60, 66)
    $btnClear.ForeColor = [System.Drawing.Color]::FromArgb(255, 235, 235, 235)
    $btnClear.Anchor = [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Right
    $btnClear.add_Click({ Invoke-FlushCache })
    $f.Controls.Add($btnClear)
    $lv.Add_DoubleClick({
        if ($script:JobList.SelectedItems.Count -gt 0) {
            $path = $script:JobPaths[$script:JobList.SelectedItems[0].Tag]
            if ($path) { Start-Process $path }
        }
    })
    $f.Add_Move({ $script:JobMoveDirty = $true })
    $f.Add_FormClosing({
        param($s, $e)
        $e.Cancel = $true
        $f.Visible = $false
        if ($script:JobMoveDirty) { Save-JobBounds }
        $script:Settings.progress.jobWindow = $false
        Save-Settings
        if ($script:MiJobWin) { $script:MiJobWin.Checked = $false }
    })
    return $f
}

function Save-JobBounds {
    if (-not $script:JobWin -or $script:JobWin.IsDisposed) { return }
    $script:Settings.appearance.jobWindowBounds = @{
        X = $script:JobWin.Left; Y = $script:JobWin.Top
        Width = $script:JobWin.Width; Height = $script:JobWin.Height
    }
    Save-Settings
    $script:JobMoveDirty = $false
}

function Show-JobWindow {
    if ($script:JobWin -and -not $script:JobWin.IsDisposed) {
        $script:JobWin.Visible = $true
    } else {
        $script:JobWin = New-JobWindowForm
        Update-JobWindow
        $script:JobWin.Show()
    }
    if ($script:MiJobWin) { $script:MiJobWin.Checked = $true }
}

function Hide-JobWindow {
    if ($script:JobWin -and -not $script:JobWin.IsDisposed) { $script:JobWin.Visible = $false }
    if ($script:MiJobWin) { $script:MiJobWin.Checked = $false }
}

function Update-JobWindow {
    if (-not $script:JobWin -or $script:JobWin.IsDisposed -or -not $script:JobWin.Visible) { return }
    $lv = $script:JobList
    $lv.BeginUpdate()
    $lv.Items.Clear()
    foreach ($id in @($script:RunningIds.Keys)) {
        $it = New-Object System.Windows.Forms.ListViewItem('running')
        $it.Tag = $id
        [void]$it.SubItems.Add($id.Substring(0, [Math]::Min(8, $id.Length)))
        [void]$it.SubItems.Add('')
        [void]$it.SubItems.Add('')
        $it.ForeColor = [System.Drawing.Color]::FromArgb(255, 240, 200, 120)
        $lv.Items.Add($it)
    }
    foreach ($id in @($script:PendingIds)) {
        $it = New-Object System.Windows.Forms.ListViewItem('pending')
        $it.Tag = $id
        [void]$it.SubItems.Add($id.Substring(0, [Math]::Min(8, $id.Length)))
        [void]$it.SubItems.Add('')
        [void]$it.SubItems.Add('')
        $it.ForeColor = [System.Drawing.Color]::FromArgb(255, 170, 170, 170)
        $lv.Items.Add($it)
    }
    foreach ($j in @($script:RecentJobs)) {
        $it = New-Object System.Windows.Forms.ListViewItem([string]$j.status)
        $it.Tag = $j.id
        $lbl = [string]$j.label
        if (-not $lbl) { $lbl = ([string]$j.id).Substring(0, [Math]::Min(8, ([string]$j.id).Length)) }
        [void]$it.SubItems.Add($lbl)
        [void]$it.SubItems.Add('')
        [void]$it.SubItems.Add([string]$j.when)
        if ($j.status -eq 'success') { $it.ForeColor = [System.Drawing.Color]::FromArgb(255, 150, 220, 150) }
        elseif ($j.status -eq 'error') { $it.ForeColor = [System.Drawing.Color]::FromArgb(255, 240, 130, 130) }
        else { $it.ForeColor = [System.Drawing.Color]::FromArgb(255, 170, 170, 170) }
        $lv.Items.Add($it)
    }
    $lv.EndUpdate()
}

# ---------- server start / configuration ----------
function Start-ComfyServer {
    $port = ([Uri]$script:ServerUrl).Port
    $cmd  = [string]$script:Settings.server.startCommand
    $root = [string]$script:Settings.server.comfyRoot
    $py   = [string]$script:Settings.server.pythonPath
    $ss   = [string]$script:Settings.server.startScript

    if ($cmd) {
        $cmd = $cmd.Replace('{port}', "$port").Replace('{root}', $root).Replace('{python}', $py)
        Start-Process -FilePath 'cmd.exe' -ArgumentList @('/c', $cmd) -WindowStyle Hidden | Out-Null
        Write-Log "start: ran custom command: $cmd"
        return $true
    }
    $pyExe  = Join-Path $root 'python_embeded\python.exe'
    $mainPy = Join-Path $root 'ComfyUI\main.py'
    if ($root -and (Test-Path $pyExe) -and (Test-Path $mainPy)) {
        $logOut = Join-Path $script:ConfigDir 'comfyui-server.log'
        $logErr = Join-Path $script:ConfigDir 'comfyui-server.err.log'
        Start-Process -FilePath $pyExe -ArgumentList @($mainPy, '--windows-standalone-build', '--disable-auto-launch', '--port', "$port") `
            -WorkingDirectory (Split-Path $mainPy) -WindowStyle Hidden `
            -RedirectStandardOutput $logOut -RedirectStandardError $logErr | Out-Null
        Write-Log "start: launched portable ComfyUI from $root (logs: $logOut)"
        return $true
    }
    if ($py -and $ss -and (Test-Path $py) -and (Test-Path $ss)) {
        Start-Process -FilePath $py -ArgumentList @("`"$ss`"", '--quiet') -WindowStyle Hidden | Out-Null
        Write-Log "start: launched via legacy python+startScript"
        return $true
    }
    Write-Log "start: no start configuration (set comfyRoot or startCommand in settings)"
    return $false
}

function New-ConfigForm {
    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'BrewTray - server configuration'
    $form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $form.MaximizeBox = $false; $form.MinimizeBox = $false
    $form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $form.TopMost = $true
    $form.ClientSize = New-Object System.Drawing.Size(480, 230)
    $form.BackColor = [System.Drawing.Color]::FromArgb(255, 246, 246, 246)

    $lblPort = New-Object System.Windows.Forms.Label
    $lblPort.Text = 'Port:'; $lblPort.Location = New-Object System.Drawing.Point(12, 16); $lblPort.AutoSize = $true
    $form.Controls.Add($lblPort)
    $tbPort = New-Object System.Windows.Forms.TextBox
    $tbPort.Text = "$(([Uri]$script:ServerUrl).Port)"; $tbPort.Location = New-Object System.Drawing.Point(120, 12); $tbPort.Size = New-Object System.Drawing.Size(70, 25)
    $form.Controls.Add($tbPort)

    $lblRoot = New-Object System.Windows.Forms.Label
    $lblRoot.Text = 'ComfyUI portable root:'; $lblRoot.Location = New-Object System.Drawing.Point(12, 52); $lblRoot.AutoSize = $true
    $form.Controls.Add($lblRoot)
    $tbRoot = New-Object System.Windows.Forms.TextBox
    $tbRoot.Text = [string]$script:Settings.server.comfyRoot; $tbRoot.Location = New-Object System.Drawing.Point(120, 48); $tbRoot.Size = New-Object System.Drawing.Size(345, 25)
    $form.Controls.Add($tbRoot)

    $lblCmd = New-Object System.Windows.Forms.Label
    $lblCmd.Text = 'Start command override (placeholders {port} {root} {python}):'
    $lblCmd.Location = New-Object System.Drawing.Point(12, 88); $lblCmd.AutoSize = $true
    $form.Controls.Add($lblCmd)
    $tbCmd = New-Object System.Windows.Forms.TextBox
    $tbCmd.Text = [string]$script:Settings.server.startCommand; $tbCmd.Location = New-Object System.Drawing.Point(12, 112); $tbCmd.Size = New-Object System.Drawing.Size(453, 56); $tbCmd.Multiline = $true
    $form.Controls.Add($tbCmd)

    $lblHint = New-Object System.Windows.Forms.Label
    $lblHint.Text = 'Start order: command > portable root > legacy python+script. Stop is always port-based.'
    $lblHint.Location = New-Object System.Drawing.Point(12, 176); $lblHint.AutoSize = $true
    $lblHint.ForeColor = [System.Drawing.Color]::FromArgb(255, 110, 110, 110)
    $form.Controls.Add($lblHint)

    $btnSave = New-Object System.Windows.Forms.Button
    $btnSave.Text = 'Save'; $btnSave.Location = New-Object System.Drawing.Point(290, 198); $btnSave.Size = New-Object System.Drawing.Size(85, 26)
    $btnSave.add_Click({
        $p = 0
        if ([int]::TryParse($tbPort.Text.Trim(), [ref]$p) -and $p -ge 1 -and $p -le 65535) {
            $h = ([Uri]$script:ServerUrl).Host
            $script:Settings.server.url = "http://${h}:$p"
            $script:ServerUrl = $script:Settings.server.url
        }
        $script:Settings.server.comfyRoot = $tbRoot.Text.Trim()
        $script:Settings.server.startCommand = $tbCmd.Text.Trim()
        Save-Settings
        Write-Log "config: saved (url=$($script:Settings.server.url) root='$($script:Settings.server.comfyRoot)')"
        Show-Balloon 'Server configuration saved.'
        $form.Close()
    })
    $form.Controls.Add($btnSave)
    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text = 'Cancel'; $btnCancel.Location = New-Object System.Drawing.Point(383, 198); $btnCancel.Size = New-Object System.Drawing.Size(85, 26)
    $btnCancel.add_Click({ $form.Close() })
    $form.Controls.Add($btnCancel)
    return $form
}

# ---------- self test (no UI): validate start path + config form ----------
if ($SelfTest) {
    Write-Log "selftest: begin"
    try {
        $f = New-ConfigForm
        $f.Dispose()
        Write-Log "selftest: config form constructs OK"
    } catch {
        Write-Log "selftest: config form FAILED: $($_.Exception.Message)"
        exit 1
    }
    try {
        $w = New-JobWindowForm
        $w.Dispose()
        Write-Log "selftest: job window constructs OK"
    } catch {
        Write-Log "selftest: job window FAILED: $($_.Exception.Message) | stack: $($_.ScriptStackTrace)"
        exit 1
    }
    if (Test-Server $script:ServerUrl) {
        Write-Log "selftest: server already online (start path not exercised)"
        exit 0
    }
    if (-not (Start-ComfyServer)) {
        Write-Log "selftest: Start-ComfyServer found no configuration"
        exit 1
    }
    for ($i = 1; $i -le 60; $i++) {
        Start-Sleep -Seconds 3
        if (Test-Server $script:ServerUrl) {
            Write-Log "selftest: server online after ~$($i * 3)s"
            exit 0
        }
    }
    Write-Log "selftest: server did not come online within 180s"
    exit 1
}

Register-ToastProtocol

# ---------- tray + menu ----------
$script:Tray = New-Object System.Windows.Forms.NotifyIcon
Set-TrayIcon 'offline'
$script:Tray.Text = 'BrewTray - starting...'
$script:Tray.Visible = $true

$menu = New-Object System.Windows.Forms.ContextMenuStrip

function New-TI([string]$text) {
    $mi = New-Object System.Windows.Forms.ToolStripMenuItem
    $mi.Text = $text
    return $mi
}

$miOpen = New-TI 'Open ComfyUI UI'
$miOpen.add_Click({ Start-Process $script:ServerUrl })
$menu.Items.Add($miOpen) | Out-Null
$script:Tray.add_DoubleClick({ Start-Process $script:ServerUrl })
$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

$miCfgSrv = New-TI 'Configure server...'
$miCfgSrv.add_Click({
    $f = New-ConfigForm
    $f.ShowDialog() | Out-Null
    $f.Dispose()
})
$menu.Items.Add($miCfgSrv) | Out-Null

$miStart = New-TI 'Start ComfyUI server'
$miStart.add_Click({
    if (Start-ComfyServer) {
        Show-Balloon 'Starting ComfyUI server...'
    } else {
        Show-Balloon 'No start configuration - use "Configure server..." first.' 'Warning'
    }
})
$menu.Items.Add($miStart) | Out-Null

$miStop = New-TI 'Stop ComfyUI server'
$miStop.add_Click({
    $port = ([Uri]$script:ServerUrl).Port
    $pids = @()
    foreach ($m in (netstat -ano -p TCP | Select-String "TCP\s+\S*:$port\s+\S+\s+LISTENING")) {
        $parts = @($m.Line -split '\s+' | Where-Object { $_ })
        if ($parts.Count -ge 1) { $pids += $parts[-1] }
    }
    $pids = @($pids | Sort-Object -Unique)
    if ($pids.Count -gt 0) {
        foreach ($p in $pids) { & taskkill /PID $p /F 2>$null | Out-Null }
        Show-Balloon "ComfyUI stopped (port $port). BrewTray exiting..."
    } else {
        Show-Balloon "No listener found on port $port."
    }
    $t = New-Object System.Windows.Forms.Timer
    $t.Interval = 1200
    $t.Add_Tick({
        $t.Stop(); $t.Dispose()
        $script:Tray.Visible = $false
        $script:Tray.Dispose()
        [System.Windows.Forms.Application]::Exit()
    })
    $t.Start()
})
$menu.Items.Add($miStop) | Out-Null
$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

$miFlush = New-TI 'Flush model cache'
$miFlush.add_Click({ Invoke-FlushCache })
$menu.Items.Add($miFlush) | Out-Null

$miClear = New-TI 'Clear queue'
$miClear.add_Click({
    if (Post-Json "$($script:ServerUrl)/queue" '{"clear": true}') {
        Show-Balloon 'Pending queue cleared.'
    } else {
        Show-Balloon 'Clear failed - is the server running?' 'Warning'
    }
})
$menu.Items.Add($miClear) | Out-Null

$miInterrupt = New-TI 'Interrupt current job'
$miInterrupt.add_Click({
    if (Post-Json "$($script:ServerUrl)/interrupt" $null) {
        Show-Balloon 'Interrupt sent.'
    } else {
        Show-Balloon 'Interrupt failed - is the server running?' 'Warning'
    }
})
$menu.Items.Add($miInterrupt) | Out-Null
$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

$script:MiJobWin = New-TI 'Job window'
$script:MiJobWin.CheckOnClick = $true
$script:MiJobWin.Checked = [bool]$script:Settings.progress.jobWindow
$script:MiJobWin.add_Click({
    if ($script:MiJobWin.Checked) {
        $script:Settings.progress.jobWindow = $true
        Save-Settings
        Show-JobWindow
    } else {
        $script:Settings.progress.jobWindow = $false
        Save-Settings
        Hide-JobWindow
    }
})
$menu.Items.Add($script:MiJobWin) | Out-Null
$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

$miPort = New-TI 'Change server port...'
$miPort.add_Click({
    $cur = ([Uri]$script:ServerUrl).Port
    $portText = [Microsoft.VisualBasic.Interaction]::InputBox('ComfyUI port number (1-65535):', 'BrewTray - server port', "$cur")
    if (-not $portText) { return }
    $p = 0
    if ([int]::TryParse($portText.Trim(), [ref]$p) -and $p -ge 1 -and $p -le 65535) {
        $script:Settings.server.url = "http://127.0.0.1:$p"
        Save-Settings
        $script:ServerUrl = $script:Settings.server.url
        if (Test-Server $script:ServerUrl) {
            $script:Online = $true
            Set-TrayIcon 'online'
            Show-Balloon "Connected to port $p."
        } else {
            $script:Online = $false
            Set-TrayIcon 'offline'
            Set-Tooltip 'ComfyUI offline'
            Show-Balloon "No ComfyUI responding on port $p." 'Warning'
        }
        Invoke-Poll
    } else {
        Show-Balloon "Invalid port: $portText" 'Warning'
    }
})
$menu.Items.Add($miPort) | Out-Null
$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

# Notifications submenu (toggles persist immediately)
$miNotif = New-TI 'Notifications'

$miPopup = New-TI 'Completion popup'
$miPopup.CheckOnClick = $true
$miPopup.Checked = [bool]$script:Settings.notifications.completionPopup
$miPopup.add_Click({ $script:Settings.notifications.completionPopup = [bool]$miPopup.Checked; Save-Settings })
$miNotif.DropDownItems.Add($miPopup) | Out-Null

$script:ModeItems = @()
$miModeToast = New-TI 'Windows toast (DND + notification center)'
$miModeToast.Tag = 'toast'
$miModeCard = New-TI 'Custom card popup'
$miModeCard.Tag = 'card'
$script:ModeItems = @($miModeToast, $miModeCard)
foreach ($mi in $script:ModeItems) {
    $mi.add_Click({
        param($s, $ev)
        $script:Settings.notifications.mode = [string]$s.Tag
        Save-Settings
        foreach ($x in $script:ModeItems) { $x.Checked = ([string]$x.Tag -eq [string]$s.Tag) }
    })
}
$miModeToast.Checked = ([string]$script:Settings.notifications.mode -ne 'card')
$miModeCard.Checked = ([string]$script:Settings.notifications.mode -eq 'card')
$miNotif.DropDownItems.Add($miModeToast) | Out-Null
$miNotif.DropDownItems.Add($miModeCard) | Out-Null
$miNotif.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null
$miBalloon = New-TI 'Completion balloon'
$miBalloon.CheckOnClick = $true
$miBalloon.Checked = [bool]$script:Settings.notifications.completionBalloon
$miBalloon.add_Click({ $script:Settings.notifications.completionBalloon = [bool]$miBalloon.Checked; Save-Settings })
$miNotif.DropDownItems.Add($miBalloon) | Out-Null

$miErr = New-TI 'Error alerts'
$miErr.CheckOnClick = $true
$miErr.Checked = [bool]$script:Settings.notifications.errorNotifications
$miErr.add_Click({ $script:Settings.notifications.errorNotifications = [bool]$miErr.Checked; Save-Settings })
$miNotif.DropDownItems.Add($miErr) | Out-Null

$miDur = New-TI 'Popup duration'
$script:durItems = @()
foreach ($s in @(1, 5, 15, 0)) {
    $di = New-TI $(if ($s -eq 0) { 'Stay until dismissed' } else { "$s s" })
    $di.Tag = $s
    $di.Checked = ([int]$script:Settings.notifications.popupSeconds -eq $s)
    $di.add_Click({
        $script:Settings.notifications.popupSeconds = [int]$di.Tag
        Save-Settings
        foreach ($x in $script:durItems) { $x.Checked = ([int]$x.Tag -eq [int]$di.Tag) }
    })
    $miDur.DropDownItems.Add($di) | Out-Null
    $script:durItems += $di
}
$miNotif.DropDownItems.Add($miDur) | Out-Null
$menu.Items.Add($miNotif) | Out-Null
$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

$miCfg = New-TI 'Open settings folder'
$miCfg.add_Click({ Start-Process explorer.exe $script:ConfigDir })
$menu.Items.Add($miCfg) | Out-Null

$miAbout = New-TI 'About'
$miAbout.add_Click({
    [System.Windows.Forms.MessageBox]::Show(
        "BrewTray v0.1.0`nsystem-tray companion for ComfyUI.`n`nZero-dependency PowerShell (WinForms). MIT (c) OozeClues",
        'About BrewTray', 'OK', 'Information') | Out-Null
})
$menu.Items.Add($miAbout) | Out-Null
$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null

$miExit = New-TI 'Exit'
$miExit.add_Click({
    $script:Tray.Visible = $false
    $script:Tray.Dispose()
    [System.Windows.Forms.Application]::Exit()
})
$menu.Items.Add($miExit) | Out-Null

$script:Tray.ContextMenuStrip = $menu

# ---------- polling timer + startup ----------
$script:PollTimer = New-Object System.Windows.Forms.Timer
$script:PollTimer.Interval = 1500
$script:PollTimer.add_Tick({ Invoke-Poll })
$script:PollTimer.Start()

if (Resolve-ServerUrl) {
    $script:Online = $true
    Set-TrayIcon 'online'
} else {
    Set-TrayIcon 'offline'
    Set-Tooltip 'ComfyUI offline'
}
Invoke-Poll
if ([bool]$script:Settings.progress.jobWindow) { Show-JobWindow }
Write-Log "boot: entering message loop"
[System.Windows.Forms.Application]::Run()
Write-Log "boot: message loop EXITED"
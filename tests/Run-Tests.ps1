<#
BrewTray tests. Run tests\run-tests.bat, or:
  powershell -NoProfile -ExecutionPolicy Bypass -STA -File tests\Run-Tests.ps1

Runs the real BrewTray.ps1 code against a fake ComfyUI on a spare port.
It is safe to run while BrewTray and ComfyUI are open:
  - settings and logs go to a temporary folder
  - the built-in default port 8188 is swapped for the fake server's port
  - opening programs, the port prompt and the clipboard are replaced by recorders
A few BrewTray windows flash up while it runs.
Exit code: 0 = all passed, 1 = something failed.

Note for editing: never call BrewTray code inside try/catch here. PowerShell
steps past a failing statement in the real app, but aborts inside a try. So
assertions record a failure instead of throwing, and any error raised by a
line of this file also fails the test.
#>
param([string]$ScriptPath = '')

$TestRepo = Split-Path -Parent $PSScriptRoot
if (-not $ScriptPath) { $ScriptPath = Join-Path $TestRepo 'BrewTray.ps1' }
if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') { Write-Host 'Run with powershell -STA (or use run-tests.bat).'; exit 1 }

$TestResults = New-Object System.Collections.ArrayList
$TestDir = Join-Path ([IO.Path]::GetTempPath()) ("brewtray-tests-" + [guid]::NewGuid().ToString('N'))
$TestMock = $null

# ---------- helpers ----------
function Test([string]$Name, [scriptblock]$Body) {
    $script:Problem = $null
    $Error.Clear()
    & $Body 2>$null | Out-Null
    $own = @($Error | Where-Object { $_.InvocationInfo -and $_.InvocationInfo.ScriptName -eq $PSCommandPath })
    if (-not $script:Problem -and $own.Count) { $script:Problem = "line $($own[-1].InvocationInfo.ScriptLineNumber): $($own[-1].Exception.Message)" }
    $problem = $script:Problem
    [void]$TestResults.Add([pscustomobject]@{ Name = $Name; Problem = $problem })
    if ($problem) { Write-Host "FAIL  $Name" -ForegroundColor Red; Write-Host "      $problem" }
    else { Write-Host "pass  $Name" -ForegroundColor Green }
}
function Add-Problem([string]$What) { if (-not $script:Problem) { $script:Problem = $What } }
function Assert-Equal($Expected, $Actual, [string]$What) {
    if ("$Expected" -cne "$Actual") { Add-Problem "${What}: expected '$Expected', got '$Actual'" }
}
function Assert-True($Value, [string]$What) { if (-not $Value) { Add-Problem $What } }

function Stop-Tests([string]$Fatal = '') {
    if ($script:PopupForm -and -not $script:PopupForm.IsDisposed) { $script:PopupForm.Close() }
    if ($script:Tray) { $script:Tray.Dispose() }
    if ($TestMock -and -not $TestMock.HasExited) { $TestMock.Kill() }
    if (Test-Path $TestDir) { Remove-Item $TestDir -Recurse -Force -ErrorAction SilentlyContinue }
    $failed = @($TestResults | Where-Object Problem).Count
    Write-Host "`n$($TestResults.Count - $failed) passed, $failed failed"
    if ($Fatal) { Write-Host "STOPPED EARLY: $Fatal" -ForegroundColor Red }
    [Environment]::Exit([int]($failed -gt 0 -or $Fatal -ne ''))
}

function Get-FreePort {
    $l = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
    $l.Start(); $p = $l.LocalEndpoint.Port; $l.Stop(); $p
}
function Set-Mock([string[]]$Pending = @(), [hashtable]$History = @{}) {
    $q = ($Pending | ForEach-Object { "[1,`"$_`",{},{},[]]" }) -join ','
    $state = @{ queue = "{`"queue_running`":[],`"queue_pending`":[$q]}"; history = $History } | ConvertTo-Json
    Invoke-RestMethod "$TestUrl/test/state" -Method Post -Body $state -ContentType 'application/json' | Out-Null
}
function Get-MockPosts { @(Invoke-RestMethod "$TestUrl/test/posts" | ForEach-Object { $_ }) }

# A history entry in ComfyUI's format: "prompt" is [number, id, nodes, extra, outputs].
function New-Entry([string]$Status = 'success', [int]$Images = 1) {
    $nodes = [ordered]@{
        '1' = @{ class_type = 'CheckpointLoaderSimple'; inputs = @{ ckpt_name = 'model.safetensors' } }
        '2' = @{ class_type = 'CLIPTextEncode'; inputs = @{ text = 'a red teapot' } }
        '3' = @{ class_type = 'CLIPTextEncode'; inputs = @{ text = 'blurry' } }
        '4' = @{ class_type = 'EmptyLatentImage'; inputs = @{ width = 512; height = 768 } }
        '5' = @{ class_type = 'KSampler'; inputs = @{ seed = 12345; steps = 20; cfg = 7; sampler_name = 'euler'; scheduler = 'normal'; positive = @('2', 0); negative = @('3', 0) } }
        '7' = @{ class_type = 'SaveImage'; inputs = @{ filename_prefix = 'pots/teapot'; images = @('6', 0) } }
    }
    $files = @(for ($i = 1; $i -le $Images; $i++) { @{ filename = "teapot_$i.png"; subfolder = 'pots'; type = 'output' } })
    $outputs = @{}
    if ($Images) { $outputs['7'] = @{ images = $files } }
    ConvertTo-Json -Depth 10 -Compress -InputObject @{ prompt = @(1, 'id', $nodes, @{}, @('7')); outputs = $outputs; status = @{ status_str = $Status; completed = $true } }
}

# Put BrewTray in a known state: connected, nothing queued, no popup.
function Reset-App {
    Set-Mock
    if ($script:PopupForm -and -not $script:PopupForm.IsDisposed) { $script:PopupForm.Close() }
    $script:ServerUrl = $TestUrl
    $script:SettingsPath = Join-Path $TestDir 'settings.json'
    $script:Settings.server.url = $TestUrl
    $script:Settings.server.comfyRoot = ''; $script:Settings.server.startCommand = ''
    $script:Settings.notifications.completionPopup = $true
    $script:SeenHistory = @{}; $script:SeededHistory = $true
    $script:RunningIds = @{}; $script:PendingIds = @(); $script:PendingPrev = @()
    $script:RecentJobs = @(); $script:JobPaths = @{}; $script:JobMeta = @{}
    $script:Launched = @(); $script:Copied = $null
    Show-JobWindow
    Invoke-Poll
}
function Get-MenuItem([string]$Text, $Items = $menu.Items) {
    $found = @($Items | Where-Object { $_.Text -eq $Text })
    if ($found.Count -ne 1) { Add-Problem "menu item '$Text' not found"; return }
    $found[0]
}
function Get-SavedSettings { Get-Content (Join-Path $TestDir 'settings.json') -Raw -Encoding UTF8 | ConvertFrom-Json }

# Recorders standing in for real side effects.
function Start-Process {
    param($FilePath, $ArgumentList, $WorkingDirectory, $WindowStyle, $RedirectStandardOutput, $RedirectStandardError)
    $script:Launched += ("$FilePath " + (@($ArgumentList) -join ' ')).Trim()
}
function Read-TestInput { $script:InputAnswer }

# Returns BrewTray's own code, minus the parts that would block or clash with a running copy.
function Get-AppCode {
    $src = Get-Content $ScriptPath -Raw -Encoding UTF8
    foreach ($swap in @(
            @('http://127.0.0.1:8188', $TestUrl),
            @('[System.Windows.Forms.Clipboard]::SetText($text)', '$script:Copied = $text'),
            @('[Microsoft.VisualBasic.Interaction]::InputBox(', 'Read-TestInput ('),
            @('$script:Tray.Visible = $true', '$script:Tray.Visible = $false'))) {
        if (-not $src.Contains($swap[0])) { Stop-Tests "BrewTray.ps1 no longer contains '$($swap[0])'; update Get-AppCode" }
        $src = $src.Replace($swap[0], $swap[1])
    }
    $errs = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($src, [ref]$null, [ref]$errs)
    if ($errs) { Stop-Tests "BrewTray.ps1 does not parse: $($errs[0].Message)" }
    $statements = @($ast.EndBlock.Statements | ForEach-Object { $_.Extent.Text })
    foreach ($skip in @('if ([System.Threading.Thread]', '$script:Mutex =', 'if (-not $SelfTest -and', 'if ($SelfTest)',
            '$script:PollTimer.Start()', '[System.Windows.Forms.Application]::Run()')) {
        $left = @($statements | Where-Object { -not $_.StartsWith($skip) })
        if ($left.Count -ne $statements.Count - 1) { Stop-Tests "BrewTray.ps1 no longer has one '$skip' statement; update Get-AppCode" }
        $statements = $left
    }
    $statements -join "`r`n"
}

# ---------- run ----------
New-Item -ItemType Directory $TestDir | Out-Null
$env:TEMP = $TestDir   # BrewTray puts popup images here
Copy-Item (Join-Path $TestRepo 'icons') $TestDir -Recurse
$TestPort = Get-FreePort
$TestUrl = "http://127.0.0.1:$TestPort"
$TestMock = Microsoft.PowerShell.Management\Start-Process powershell -PassThru -WindowStyle Hidden -ArgumentList @(
    '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSScriptRoot\MockComfyUI.ps1`"", '-Port', $TestPort, '-ParentPid', $PID)
$up = $false
for ($i = 0; $i -lt 40 -and -not $up; $i++) {
    try { Invoke-RestMethod "$TestUrl/queue" -TimeoutSec 2 | Out-Null; $up = $true } catch { Start-Sleep -Milliseconds 250 }
}
if (-not $up) { Stop-Tests 'the fake ComfyUI did not start' }

# Errors escaping a window event stop the run instead of opening a dialog that waits forever.
Add-Type -AssemblyName System.Windows.Forms
[System.Windows.Forms.Application]::SetUnhandledExceptionMode('ThrowException')
$ConfigDir = $TestDir; $ServerUrl = ''; $SelfTest = $false
. ([scriptblock]::Create((Get-AppCode)))

Write-Host "`nFiles"
Test 'setup script parses and is ASCII-only, as it promises' {
    $p = Join-Path $TestRepo 'tools\agent_setup.ps1'; $errs = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($p, [ref]$null, [ref]$errs)
    Assert-Equal 0 @($errs).Count 'parse errors'
    Assert-Equal 0 @([IO.File]::ReadAllBytes($p) | Where-Object { $_ -gt 127 }).Count 'non-ASCII bytes'
}
Test 'example settings are valid JSON' {
    Assert-True (Get-Content (Join-Path $TestRepo 'settings.example.json') -Raw | ConvertFrom-Json).server.url 'server.url missing'
}
Test 'setup dry run reports OK and installs nothing' {
    $target = Join-Path $TestDir 'dry'
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $TestRepo 'tools\agent_setup.ps1') -DryRun -InstallDir $target -Port $TestPort
    Assert-Equal 'SETUP OK' @($out)[-1] 'last line'
    Assert-True (-not (Test-Path $target)) 'dry run created the install folder'
}

Write-Host "`nSettings and connection"
Test 'first start writes default settings' { Assert-Equal $TestUrl (Get-SavedSettings).server.url 'saved url' }
Test 'partial settings keep defaults for the rest' {
    $script:SettingsPath = Join-Path $TestDir 'partial.json'
    '{"notifications":{"popupSeconds":15}}' | Set-Content $script:SettingsPath
    $loaded = Load-Settings
    Assert-Equal 15 $loaded.notifications.popupSeconds 'popupSeconds'
    Assert-Equal 'bottom-right' $loaded.appearance.popupPosition 'popupPosition'
}
Test 'broken settings file falls back to defaults' {
    $script:SettingsPath = Join-Path $TestDir 'broken.json'
    '{ not json' | Set-Content $script:SettingsPath
    Assert-Equal 5 (Load-Settings).notifications.popupSeconds 'popupSeconds'
}
Test 'connects and shows the online icon' {
    Reset-App
    Assert-True $script:Online 'not online'
    Assert-Equal 'online' $script:AppliedIcon 'icon'
}
Test 'dead configured port latches to the default port' {
    Reset-App
    $script:Settings.server.url = "http://127.0.0.1:$(Get-FreePort)"
    Assert-True (Resolve-ServerUrl) 'did not connect'
    Assert-Equal $TestUrl $script:ServerUrl 'server url'
}

Write-Host "`nJobs"
Test 'existing history is not replayed at startup' {
    Reset-App
    $script:SeededHistory = $false
    Set-Mock -History @{ old = (New-Entry) }
    Invoke-Poll; Invoke-Poll
    Assert-Equal 0 @($script:RecentJobs).Count 'job rows'
    Assert-True (-not $script:PopupForm) 'popup shown'
}
Test 'job goes pending, running, finished' {
    Reset-App
    Set-Mock -Pending 'job1'; Invoke-Poll
    Assert-Equal 'job1' ($script:PendingIds -join ',') 'pending'
    Assert-Equal 'busy' $script:AppliedIcon 'icon'
    Set-Mock; Invoke-Poll
    Assert-True $script:RunningIds.ContainsKey('job1') 'not shown as running'
    Assert-Equal 'running' $script:JobList.Items[0].Text 'row'
    Set-Mock -History @{ job1 = (New-Entry) }; Invoke-Poll
    Assert-Equal 0 $script:RunningIds.Count 'still running'
    Assert-Equal 'success' $script:JobList.Items[0].Text 'row'
    Assert-Equal 'online' $script:AppliedIcon 'icon'
}
Test 'finished job raises no hidden script errors' {
    Reset-App
    $script:Settings.notifications.completionPopup = $false
    Set-Mock -History @{ job1 = (New-Entry) }
    $Error.Clear(); Invoke-Poll
    if ($Error.Count) { Add-Problem "$($Error.Count) error(s), first: $($Error[-1].Exception.Message) at: $($Error[-1].InvocationInfo.Line.Trim())" }
}
Test 'finished job shows a popup with the image' {
    Reset-App
    Set-Mock -History @{ job1 = (New-Entry) }; Invoke-Poll
    Assert-True ($script:PopupForm -and $script:PopupForm.Visible) 'no popup'
    $pic = @($script:PopupForm.Controls | Where-Object { $_ -is [System.Windows.Forms.PictureBox] })[0]
    Assert-Equal 64 $pic.Image.Width 'image width'
}
Test 'popup shows the image name and folder' {
    Reset-App
    Set-Mock -History @{ job1 = (New-Entry -Images 3) }; Invoke-Poll
    $text = @($script:PopupForm.Controls | Where-Object { $_ -is [System.Windows.Forms.Label] })[0].Text -replace '\s+', ' '
    Assert-Equal 'teapot pots (+2 more)' $text 'popup text'
}
Test 'popup can be turned off' {
    Reset-App
    $script:Settings.notifications.completionPopup = $false
    Set-Mock -History @{ job1 = (New-Entry) }; Invoke-Poll
    Assert-True (-not $script:PopupForm) 'popup shown'
    Assert-Equal 1 @($script:RecentJobs).Count 'job rows'
}
Test 'popup closes when its time is up and deletes its temp file' {
    Reset-App
    Set-Mock -History @{ job1 = (New-Entry) }; Invoke-Poll
    $file = $script:PopupImgFile
    Assert-True (Test-Path $file) 'temp image missing'
    $script:PopupExpiresAt = (Get-Date).AddSeconds(-1); Invoke-Poll
    Assert-True (-not $script:PopupForm) 'popup still open'
    Assert-True (-not (Test-Path $file)) 'temp image left behind'
}
Test 'popup Folder button opens the image folder' {
    Reset-App
    $root = Join-Path $TestDir 'root'; $want = Join-Path $root 'ComfyUI\output\pots'
    New-Item -ItemType Directory $want -Force | Out-Null
    $script:Settings.server.comfyRoot = $root
    Show-Popup (Join-Path $TestDir 'x.png') 'teapot' 'pots' ''
    @($script:PopupForm.Controls | Where-Object { $_.Text -eq 'Folder' })[0].PerformClick()
    Assert-Equal "explorer.exe $want" @($script:Launched)[0] 'opened'
}
Test 'failed job gets an error row and no popup' {
    Reset-App
    Set-Mock -History @{ bad = (New-Entry -Status error -Images 0) }; Invoke-Poll
    Assert-Equal 'error' $script:JobList.Items[0].Text 'row'
    Assert-True (-not $script:PopupForm) 'popup shown'
}
Test 'job window shows seed, prompt and memory' {
    Reset-App
    Set-Mock -History @{ job1 = (New-Entry) }; Invoke-Poll
    Assert-Equal '#12345 | a red teapot' $script:JobList.Items[0].SubItems[1].Text 'job text'
    Assert-Equal 'VRAM in use 2 / 8 GB  |  RAM in use 8 / 16 GB' $script:JobStatsLabel.Text 'memory text'
}
Test 'right-click copies prompt, negative, seed, sampler and id' {
    Reset-App
    Set-Mock -History @{ job1 = (New-Entry) }; Invoke-Poll
    $script:LastRightRow = $script:JobList.Items[0]
    $want = [ordered]@{
        'Copy prompt' = 'a red teapot'; 'Copy negative prompt' = 'blurry'; 'Copy seed' = '12345'; 'Copy job id' = 'job1'
        'Copy sampler settings' = 'seed 12345 | steps 20 | cfg 7 | euler / normal | 512x768 | model.safetensors'
    }
    foreach ($k in $want.Keys) {
        $script:Copied = $null
        (Get-MenuItem $k $script:JobList.ContextMenuStrip.Items).PerformClick()
        Assert-Equal $want[$k] $script:Copied $k
    }
}

Write-Host "`nTray menu"
Test 'Flush, Clear queue and Interrupt send the right requests' {
    Reset-App
    'Flush model cache', 'Clear queue', 'Interrupt current job' | ForEach-Object { (Get-MenuItem $_).PerformClick() }
    Assert-Equal '/free {"unload_models": true, "free_memory": true}; /queue {"clear": true}; /interrupt' ((Get-MockPosts) -join '; ') 'requests'
}
Test 'Open ComfyUI UI opens the server address' {
    Reset-App
    (Get-MenuItem 'Open ComfyUI UI').PerformClick()
    Assert-Equal $TestUrl @($script:Launched)[0] 'opened'
}
Test 'each popup duration is saved and ticked' {
    Reset-App
    $items = (Get-MenuItem 'Popup duration' (Get-MenuItem 'Notifications').DropDownItems).DropDownItems
    foreach ($w in @(@('1 s', 1), @('5 s', 5), @('15 s', 15), @('Stay until dismissed', 0))) {
        (Get-MenuItem $w[0] $items).PerformClick()
        Assert-Equal $w[1] (Get-SavedSettings).notifications.popupSeconds "saved after '$($w[0])'"
        Assert-Equal $w[0] (@($items | Where-Object Checked | ForEach-Object Text) -join ',') 'ticked'
    }
}
Test 'Completion popup toggle is saved' {
    Reset-App
    $mi = Get-MenuItem 'Completion popup' (Get-MenuItem 'Notifications').DropDownItems
    $mi.PerformClick(); Assert-Equal $false (Get-SavedSettings).notifications.completionPopup 'after off'
    $mi.PerformClick(); Assert-Equal $true (Get-SavedSettings).notifications.completionPopup 'after on'
}
Test 'closing the job window hides it, and the menu brings it back' {
    Reset-App
    $script:JobWin.Close()
    Assert-Equal $false $script:JobWin.Visible 'visible'
    Assert-Equal $false (Get-SavedSettings).progress.jobWindow 'saved'
    (Get-MenuItem 'Job window').PerformClick()
    Assert-Equal $true $script:JobWin.Visible 'visible again'
}
Test 'Change port saves a valid port and ignores bad input' {
    Reset-App
    Save-Settings
    $mi = Get-MenuItem 'Change server port...'
    foreach ($wrong in 'abc', '70000', '') {
        $script:InputAnswer = $wrong; $mi.PerformClick()
        Assert-Equal $TestUrl (Get-SavedSettings).server.url "after '$wrong'"
    }
    $p = Get-FreePort; $script:InputAnswer = "$p"; $mi.PerformClick()
    Assert-Equal "http://127.0.0.1:$p" (Get-SavedSettings).server.url 'saved url'
}
Test 'Start uses the custom command and fills in placeholders' {
    Reset-App
    $script:Settings.server.startCommand = 'run {root} {port}'; $script:Settings.server.comfyRoot = 'C:\Comfy'
    (Get-MenuItem 'Start ComfyUI server').PerformClick()
    Assert-Equal "cmd.exe /c run C:\Comfy $TestPort" @($script:Launched)[0] 'command'
}
Test 'Start without configuration launches nothing' {
    Reset-App
    (Get-MenuItem 'Start ComfyUI server').PerformClick()
    Assert-Equal 0 @($script:Launched).Count 'launches'
}

# Last: this one really kills the fake server.
Test 'Stop kills the server on the connected port, then shows offline' {
    Reset-App
    $owner = @(Get-NetTCPConnection -State Listen -LocalPort $TestPort | ForEach-Object OwningProcess)
    if ("$owner" -ne "$($TestMock.Id)") { Add-Problem 'port is not owned by the fake server; not clicking Stop'; return }
    (Get-MenuItem 'Stop ComfyUI server').PerformClick()
    Assert-True ($TestMock.WaitForExit(5000)) 'server still running'
    Invoke-Poll
    Assert-Equal 'offline' $script:AppliedIcon 'icon'
}

Stop-Tests

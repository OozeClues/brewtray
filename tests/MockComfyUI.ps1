<#
Fake ComfyUI server for the BrewTray tests. Started by Run-Tests.ps1.
Uses a plain TcpListener on purpose: HttpListener ports belong to the Windows
System process, which would make the "Stop server" test unsafe.
Exits when the test runner exits.
#>
param([Parameter(Mandatory)][int]$Port, [Parameter(Mandatory)][int]$ParentPid)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$bmp = New-Object System.Drawing.Bitmap(64, 64)
$ms = New-Object System.IO.MemoryStream
$bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
$png = $ms.ToArray()

$queue = '{"queue_running":[],"queue_pending":[]}'
$history = @{}
$posts = New-Object System.Collections.ArrayList

$listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $Port)
$listener.Start()
while ($true) {
    if (-not $listener.Pending()) {
        if (-not (Get-Process -Id $ParentPid -ErrorAction SilentlyContinue)) { break }
        Start-Sleep -Milliseconds 5
        continue
    }
    $client = $listener.AcceptTcpClient()
    try {
        $client.ReceiveTimeout = 3000
        $stream = $client.GetStream()
        $head = New-Object System.Text.StringBuilder
        while (-not $head.ToString().EndsWith("`r`n`r`n")) {
            $b = $stream.ReadByte()
            if ($b -lt 0) { throw 'connection closed' }
            [void]$head.Append([char]$b)
        }
        $headText = $head.ToString()
        $method, $target = ($headText -split "`r`n")[0] -split ' '
        $target = @($target)[0]
        if ($headText -match '(?im)^Expect:\s*100-continue') {
            $c = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 100 Continue`r`n`r`n")
            $stream.Write($c, 0, $c.Length)
        }
        $body = ''
        if ($headText -match '(?im)^Content-Length:\s*(\d+)') {
            $len = [int]$Matches[1]; $buf = New-Object byte[] $len; $got = 0
            while ($got -lt $len) {
                $n = $stream.Read($buf, $got, $len - $got)
                if ($n -le 0) { throw 'connection closed' }
                $got += $n
            }
            $body = [Text.Encoding]::UTF8.GetString($buf)
        }

        $path = ($target -split '\?')[0]
        $status = '200 OK'; $type = 'application/json'; $text = '{}'; $bytes = $null
        if ($path -eq '/test/state') {
            # Test control: replace the queue and history.
            $state = $body | ConvertFrom-Json
            $queue = [string]$state.queue
            $history = @{}
            foreach ($p in $state.history.PSObject.Properties) { $history[$p.Name] = [string]$p.Value }
            $posts.Clear()
        } elseif ($path -eq '/test/posts') {
            # Test control: list the POST requests received.
            $text = ConvertTo-Json -InputObject @($posts.ToArray())
        } elseif ($method -eq 'POST') {
            [void]$posts.Add("$path $body".Trim())
        } elseif ($path -eq '/queue') {
            $text = $queue
        } elseif ($path -eq '/history') {
            $text = '{' + (($history.Keys | ForEach-Object { "`"$_`":$($history[$_])" }) -join ',') + '}'
        } elseif ($path -like '/history/*') {
            $id = $path.Substring(9)
            if ($history.ContainsKey($id)) { $text = "{`"$id`":$($history[$id])}" }
        } elseif ($path -eq '/system_stats') {
            $text = '{"system":{"ram_total":17179869184,"ram_free":8589934592},"devices":[{"vram_total":8589934592,"vram_free":6442450944}]}'
        } elseif ($path -eq '/view') {
            $bytes = $png; $type = 'image/png'
        } else {
            $status = '404 Not Found'
        }

        if ($null -eq $bytes) { $bytes = [Text.Encoding]::UTF8.GetBytes($text) }
        $h = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 $status`r`nContent-Type: $type`r`nContent-Length: $($bytes.Length)`r`nConnection: close`r`n`r`n")
        $stream.Write($h, 0, $h.Length)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush()
    } catch { } finally { $client.Close() }
}
$listener.Stop()

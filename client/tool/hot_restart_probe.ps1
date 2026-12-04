$ErrorActionPreference = 'Stop'
$clientDir = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$flutter = (Get-Command flutter.bat -ErrorAction Stop).Source

$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $flutter
$psi.Arguments = 'run -d windows --machine'
$psi.WorkingDirectory = $clientDir
$psi.UseShellExecute = $false
$psi.RedirectStandardInput = $true
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true

$proc = [System.Diagnostics.Process]::Start($psi)
$stdout = $proc.StandardOutput
$stderr = $proc.StandardError
$appId = $null
$deadline = (Get-Date).AddMinutes(4)

while ((Get-Date) -lt $deadline -and -not $proc.HasExited) {
    $line = $stdout.ReadLine()
    if ($null -eq $line) {
        Start-Sleep -Milliseconds 200
        continue
    }
    Write-Output $line
    if ($null -eq $appId -and $line -match '"appId"\s*:\s*"([^"]+)"') {
        $appId = $Matches[1]
    }
    if ($line -match '"app\.started"') {
        break
    }
}

if ($null -eq $appId) {
    Write-Output 'MISSING_APP_ID'
    exit 1
}

if ($proc.HasExited) {
    Write-Output "FLUTTER_EXITED_EARLY:$($proc.ExitCode)"
    exit 1
}

$script:restartId = 0
function Invoke-HotRestart {
    $script:restartId += 1
    $cmd = '[{"id":' + $script:restartId + ',"method":"app.restart","params":{"appId":"' + $appId + '","fullRestart":true,"reason":"manual","pause":false}}]'
    $proc.StandardInput.WriteLine($cmd)
    $proc.StandardInput.Flush()
}

function Drain-Output {
    $end = (Get-Date).AddSeconds(2)
    while ((Get-Date) -lt $end) {
        if ($stdout.Peek() -ge 0) {
            $line = $stdout.ReadLine()
            if ($null -ne $line) { Write-Output $line }
        } elseif ($stderr.Peek() -ge 0) {
            $line = $stderr.ReadLine()
            if ($null -ne $line) { Write-Output "stderr:$line" }
        } else {
            Start-Sleep -Milliseconds 100
        }
    }
}

Start-Sleep -Seconds 3
$before = Get-Process music_client -ErrorAction SilentlyContinue
Write-Output ("music_client_before_restart=$([bool]$before)")
Invoke-HotRestart
Start-Sleep -Seconds 12
Drain-Output
$client1 = Get-Process music_client -ErrorAction SilentlyContinue
Write-Output ("music_client_after_1=$([bool]$client1)")
if (-not $client1) {
    Write-Output 'CLIENT_GONE_AFTER_FIRST_RESTART'
    exit 2
}

Invoke-HotRestart
Start-Sleep -Seconds 12
Drain-Output
$client2 = Get-Process music_client -ErrorAction SilentlyContinue
Write-Output ("music_client_after_2=$([bool]$client2)")
if (-not $client2) {
    Write-Output 'CLIENT_GONE_AFTER_SECOND_RESTART'
    exit 2
}

if ($proc.HasExited) {
    Write-Output "LOST_CONNECTION_AFTER_RESTART: exit $($proc.ExitCode)"
    exit 2
}

Write-Output 'HOT_RESTART_OK_PROCESS_ALIVE'
$proc.StandardInput.WriteLine('[{"id":99,"method":"app.stop","params":{"appId":"' + $appId + '"}}]')
Start-Sleep -Seconds 3
if (-not $proc.HasExited) {
    $proc.Kill()
}
Write-Output 'DONE'
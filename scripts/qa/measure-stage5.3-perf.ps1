param(
    [int]$Samples = 10,
    [int]$IntervalMs = 500
)

$ErrorActionPreference = 'SilentlyContinue'

$appProcs = Get-Process -Name "liquid-taskbar"
if (-not $appProcs) {
    Write-Output "ERROR: liquid-taskbar.exe is not running."
    exit 1
}

$appPids = $appProcs | Select-Object -ExpandProperty Id

# Collect direct and child msedgewebview2 processes belonging to liquid-taskbar
$cimProcs = Get-CimInstance Win32_Process -Filter "Name = 'msedgewebview2.exe' OR Name = 'liquid-taskbar.exe'"
$targetPids = New-Object System.Collections.Generic.HashSet[int]
foreach ($p in $appPids) { [void]$targetPids.Add([int]$p) }

$added = $true
while ($added) {
    $added = $false
    foreach ($cp in $cimProcs) {
        if ($targetPids.Contains([int]$cp.ParentProcessId) -and -not $targetPids.Contains([int]$cp.ProcessId)) {
            [void]$targetPids.Add([int]$cp.ProcessId)
            $added = $true
        }
    }
}

$cpuCount = [Environment]::ProcessorCount
Write-Output ("Target PIDs: " + (($targetPids | Sort-Object) -join ", ") + " (Logical CPUs: $cpuCount)")

# Initial CPU baseline
$prevCpu = @{}
foreach ($id in $targetPids) {
    $pr = Get-Process -Id $id
    if ($pr) { $prevCpu[$id] = $pr.TotalProcessorTime.TotalMilliseconds }
}
$prevWall = [DateTime]::UtcNow

$appCpuPctSamples = @()
$wvCpuPctSamples = @()
$totalCpuPctSamples = @()
$totalWsMbSamples = @()
$totalPrivMbSamples = @()
$gpuPctSamples = @()

for ($i = 1; $i -le $Samples; $i++) {
    Start-Sleep -Milliseconds $IntervalMs
    $now = [DateTime]::UtcNow
    $wallMs = ($now - $prevWall).TotalMilliseconds
    $prevWall = $now

    $appCpuMs = 0.0
    $wvCpuMs = 0.0
    $wsBytes = 0L
    $privBytes = 0L

    foreach ($id in @($targetPids)) {
        $pr = Get-Process -Id $id
        if (-not $pr) { continue }
        $curCpu = $pr.TotalProcessorTime.TotalMilliseconds
        $delta = $curCpu - ($prevCpu[$id])
        $prevCpu[$id] = $curCpu
        if ($appPids -contains $id) {
            $appCpuMs += $delta
        } else {
            $wvCpuMs += $delta
        }
        $wsBytes += $pr.WorkingSet64
        $privBytes += $pr.PrivateMemorySize64
    }

    $appPct = ($appCpuMs / ($wallMs * $cpuCount)) * 100.0
    $wvPct = ($wvCpuMs / ($wallMs * $cpuCount)) * 100.0
    $totPct = $appPct + $wvPct

    $appCpuPctSamples += $appPct
    $wvCpuPctSamples += $wvPct
    $totalCpuPctSamples += $totPct
    $totalWsMbSamples += ($wsBytes / 1MB)
    $totalPrivMbSamples += ($privBytes / 1MB)

    # Sample Windows GPU Engine utilization per target PID if available
    $gpuSum = 0.0
    $gpuCounter = Get-Counter "\GPU Engine(*)\Utilization Percentage" -ErrorAction SilentlyContinue
    if ($gpuCounter) {
        foreach ($s in $gpuCounter.CounterSamples) {
            foreach ($id in $targetPids) {
                if ($s.InstanceName -match ("pid_" + $id + "_")) {
                    $gpuSum += $s.CookedValue
                    break
                }
            }
        }
        $gpuPctSamples += $gpuSum
    }
}

function Stats($arr) {
    if (-not $arr -or $arr.Count -eq 0) { return "n/a" }
    $sorted = $arr | Sort-Object
    $avg = ($arr | Measure-Object -Average).Average
    $p95Idx = [Math]::Min($sorted.Count - 1, [int][Math]::Ceiling($sorted.Count * 0.95) - 1)
    $max = $sorted[$sorted.Count - 1]
    return ("avg={0:N2}, p95={1:N2}, max={2:N2}" -f $avg, $sorted[$p95Idx], $max)
}

Write-Output ("Host CPU % (of total system): " + (Stats $appCpuPctSamples))
Write-Output ("WebView2 CPU % (of total system): " + (Stats $wvCpuPctSamples))
Write-Output ("Combined App+WebView2 CPU %: " + (Stats $totalCpuPctSamples))
Write-Output ("Combined WorkingSet MB: " + (Stats $totalWsMbSamples))
Write-Output ("Combined PrivateMemory MB: " + (Stats $totalPrivMbSamples))
if ($gpuPctSamples.Count -gt 0) {
    Write-Output ("Process GPU Engine % (sum across engines): " + (Stats $gpuPctSamples))
} else {
    Write-Output "Process GPU Engine %: counter unavailable"
}

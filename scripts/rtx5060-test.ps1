# Run twice in the same scene: -UpstreamPool, then without it.
# Logs stay outside the repository. No game files are collected.
param(
    [Parameter(Mandatory)][string]$Exe,
    [ValidateSet('series-s', 'series-x')][string]$Console = 'series-s',
    [string]$Binary = (Join-Path $PSScriptRoot '..\target\diag\victory.exe'),
    [switch]$UpstreamPool,
    [ValidateRange(0,4096)][int]$SpareMiB = 256,
    [int]$GpuIndex = 0
)
$ErrorActionPreference = 'Stop'
$Binary = (Resolve-Path -LiteralPath $Binary).Path
$Exe = (Resolve-Path -LiteralPath $Exe).Path
$mode = if ($UpstreamPool) { 'upstream-pool' } else { 'capped-pool' }
$folder = Join-Path $env:LOCALAPPDATA ('victory\diagnostics\' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff') + '-' + $mode)
New-Item -ItemType Directory -Path $folder -Force | Out-Null
$saved = @{}
Get-ChildItem Env:VICTORY_* | ForEach-Object { $saved[$_.Name] = $_.Value }
$paths = @('VICTORY_CONFIG','VICTORY_GAME_DIR','VICTORY_CACHE_DIR','VICTORY_DATA_DIR','VICTORY_FIDELITYFX_DIR')
$sampler = $null
$exitCode = 1
try {
    # Same settings in both runs; only idle-block retention changes.
    Get-ChildItem Env:VICTORY_* | Where-Object Name -NotIn $paths | ForEach-Object { Remove-Item ('Env:' + $_.Name) }
    $env:VICTORY_LOG = 'info'
    $env:VICTORY_D3D12_DRED = 'light'
    if (-not $UpstreamPool) { $env:VICTORY_POOL_SPARE_MIB = [string]$SpareMiB }
    @("mode=$mode", "console=$Console", "binary=$Binary", "binary_sha256=$((Get-FileHash -LiteralPath $Binary -Algorithm SHA256).Hash)", "started=$([DateTime]::UtcNow.ToString('o'))") |
        Set-Content (Join-Path $folder 'run.txt')
    Get-ChildItem Env:VICTORY_* | Sort-Object Name | Format-Table -AutoSize | Out-String -Width 4096 |
        Set-Content (Join-Path $folder 'settings.txt')
    $smi = Get-Command nvidia-smi -ErrorAction SilentlyContinue
    if ($smi) {
        $sampler = Start-Process -FilePath $smi.Source -ArgumentList @('-i', [string]$GpuIndex, '--query-gpu=timestamp,name,driver_version,utilization.gpu,memory.used,memory.total', '--format=csv', '-l', '1') -PassThru -NoNewWindow -RedirectStandardOutput (Join-Path $folder 'gpu.csv') -RedirectStandardError (Join-Path $folder 'gpu-errors.txt')
    } else {
        'nvidia-smi unavailable: GPU utilization was not sampled.' | Set-Content (Join-Path $folder 'gpu-errors.txt')
        Write-Warning 'nvidia-smi unavailable; runtime DXGI memory counters remain available.'
    }
    Write-Host "Logs: $folder"
    Write-Host 'Close the application normally after the test. Keep the scene and duration comparable.'
    Push-Location (Join-Path $PSScriptRoot '..')
    try {
        # Start-Process quotes paths containing spaces for Windows PowerShell too.
        $process = Start-Process -FilePath $Binary -ArgumentList @('run', ('"' + $Exe + '"'), '--console', $Console, '--execute') -PassThru -Wait -NoNewWindow -RedirectStandardOutput (Join-Path $folder 'stdout.log') -RedirectStandardError (Join-Path $folder 'runtime.log')
        $exitCode = $process.ExitCode
    } finally { Pop-Location }
} finally {
    if ($sampler -and -not $sampler.HasExited) { Stop-Process -Id $sampler.Id }
    Get-ChildItem Env:VICTORY_* | ForEach-Object { Remove-Item ('Env:' + $_.Name) }
    foreach ($name in $saved.Keys) { Set-Item ('Env:' + $name) $saved[$name] }
    "exit_code=$exitCode" | Add-Content (Join-Path $folder 'run.txt')
    Write-Host "Logs saved: $folder"
}
if ($exitCode -ne 0) { throw "VIctory exited with code $exitCode. See $folder\runtime.log" }

[CmdletBinding()]
param([switch]$RemoveLocalState)

$ErrorActionPreference = 'Stop'
Unregister-ScheduledTask -TaskName 'Submitting Hours Notifier' -Confirm:$false -ErrorAction SilentlyContinue
if ($RemoveLocalState) {
    $statePath = Join-Path $env:LOCALAPPDATA 'SubmittingHoursNotifier\state.json'
    if (Test-Path -LiteralPath $statePath) { Remove-Item -LiteralPath $statePath -Force }
}
Write-Host 'Scheduled task removed. Project files and configuration were left intact.'

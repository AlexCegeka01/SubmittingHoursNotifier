[CmdletBinding()]
param([string]$ConfigPath = (Join-Path $PSScriptRoot 'config.json'))

$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $ConfigPath)) { throw "Configuration file not found: $ConfigPath" }
$config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
try {
    $time = [datetime]::ParseExact($config.ScheduleTime, 'HH:mm', [Globalization.CultureInfo]::InvariantCulture)
}
catch {
    throw "ScheduleTime must use 24-hour HH:mm format, for example 17:00."
}

$pwsh = (Get-Command pwsh -ErrorAction Stop).Source
$arguments = '-NoProfile -ExecutionPolicy Bypass -File "{0}" -Mode Check -ConfigPath "{1}"' -f `
    (Join-Path $PSScriptRoot 'SubmittingHoursNotifier.ps1'), $ConfigPath
$action = New-ScheduledTaskAction -Execute $pwsh -Argument $arguments -WorkingDirectory $PSScriptRoot
$trigger = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Monday, Tuesday, Wednesday, Thursday, Friday -At $time
$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 2)
Register-ScheduledTask -TaskName 'Submitting Hours Notifier' -Action $action -Trigger $trigger `
    -Principal $principal -Settings $settings -Description 'Reminds Alexandru to submit daily time in 7pace and Camis.' -Force | Out-Null
Write-Host "Registered weekday reminder for $($config.ScheduleTime). The task runs when you are signed in."

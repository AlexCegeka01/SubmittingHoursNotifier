[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'PowerShell 7 or later is required. Run this script with pwsh.' }
$configPath = Join-Path $PSScriptRoot 'config.json'
if (-not (Test-Path -LiteralPath $configPath)) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'config.template.json') -Destination $configPath
}
& (Join-Path $PSScriptRoot 'Register-Task.ps1') -ConfigPath $configPath
Write-Host "Installed. Edit '$configPath' to configure integrations; mock mode works immediately."
Write-Host "To launch the interface: pwsh -NoProfile -File `"$PSScriptRoot\SubmittingHoursNotifier.ps1`""

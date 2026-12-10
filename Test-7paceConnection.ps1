[CmdletBinding()]
param(
    [datetime]$Date = (Get-Date),
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'config.json'),
    [string]$SaveSanitizedPath = ''
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'SubmittingHoursNotifier.psm1') -Force
if (-not (Test-Path -LiteralPath $ConfigPath)) {
    throw "Configuration file not found: $ConfigPath. Run Install.ps1 first."
}
$config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json -AsHashtable

try {
    $report = Get-SHN7paceReport -Config $config -Date $Date
}
catch {
    throw 'Unable to verify 7pace connectivity. Check the URL, Credential Manager token, permissions, and connection. Request details are not printed to protect credentials.'
}

$sanitizedEntries = @($report.Entries | ForEach-Object {
    [pscustomobject]@{
        TimeEntryId = $_.WorklogId
        RegistrationDate = $_.RegistrationDate
        DurationSeconds = $_.DurationSeconds
        DurationHours = $_.DurationHours
        WorkItemId = $_.WorkItemId
        WorkItemTitle = $_.Title
        WorkItemType = $_.Type
        ParentWorkItemId = $_.ParentId
        ParentWorkItemTitle = $_.ParentTitle
        ParentWorkItemType = $_.ParentType
        Project = $_.Project
        WorkOrder = $_.WorkOrder
        BudgetId = $_.BudgetId
        BudgetAssignmentType = $_.BudgetAssignmentType
    }
})
$json = ConvertTo-Json -InputObject $sanitizedEntries -Depth 10
Write-Output $json
if ($SaveSanitizedPath) {
    Set-Content -LiteralPath $SaveSanitizedPath -Value $json -Encoding utf8
}

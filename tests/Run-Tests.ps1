$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\SubmittingHoursNotifier.psm1') -Force
$script:passed = 0
$script:failed = 0

function Assert-Equal {
    param($Actual, $Expected, [string]$Name)
    if ($Actual -eq $Expected) {
        $script:passed++
        Write-Host "PASS $Name"
    }
    else {
        $script:failed++
        Write-Host "FAIL $Name (expected '$Expected', got '$Actual')"
    }
}

$date = [datetime]'2026-12-03'
$config = Get-Content (Join-Path $PSScriptRoot '..\config.template.json') -Raw | ConvertFrom-Json -AsHashtable
$fixturePath = Join-Path $PSScriptRoot 'fixtures\7pace-worklogs-sample.json'
$fixture = Get-Content -LiteralPath $fixturePath -Raw | ConvertFrom-Json -AsHashtable

$empty = Get-SHNStatus -Date $date -AzureReachable $true -Breakdown @{
    'QPRK400.100' = 0; 'QPRK403.100' = 0
} -CamisSubmitted $false -EntryCount 0
Assert-Equal $empty.Code 'NoEntries' 'No time entries'
Assert-Equal $empty.Message 'No 7pace working time was found for 2026-12-03. Please register your 8 working hours and submit them in Camis.' 'No-entry reminder text'
$emptyAfterCamis = Get-SHNStatus -Date $date -AzureReachable $true `
    -Breakdown @{ 'QPRK400.100' = 0; 'QPRK403.100' = 0 } -CamisSubmitted $true -EntryCount 0
Assert-Equal $emptyAfterCamis.Message 'No 7pace working time was found for 2026-12-03. Please register your 8 working hours.' 'Submitted Camis stops Camis reminders when there are no 7pace entries'

$oneEntry = $fixture.value[0].Clone()
$oneEntry.PeriodLength = 28800
$requestCapture = [pscustomobject]@{ Uri = '' }
$requestHandler = { param($uri) $requestCapture.Uri = $uri; $fixture }.GetNewClosure()
$oneReport = Get-SHN7paceReport -Config $config -Date $date -RequestHandler $requestHandler
Assert-Equal $oneReport.EntryCount 3 'Report extracts all fixture entries'
$decodedQuery = [uri]::UnescapeDataString(([uri]$requestCapture.Uri).Query)
Assert-Equal ($requestCapture.Uri -like 'https://cgk-qpark.timehub.7pace.com/api/odata/v3.2/workLogsWorkItems*') $true 'Uses documented v3.2 worklog endpoint'
Assert-Equal ($decodedQuery.Contains('prefilter=Me')) $true 'Query restricts records to authenticated user'
Assert-Equal ($decodedQuery.Contains("System_TeamProject eq 'C2C-Pass-Digital'")) $true 'Query filters the configured DevOps project'
Assert-Equal ($decodedQuery.Contains('$expand=Parent')) $true 'Query requests the documented parent work item'
$noRowsReport = Get-SHN7paceReport -Config $config -Date $date -RequestHandler { param($uri) @{ value = @() } }
Assert-Equal $noRowsReport.EntryCount 0 'Successful empty API response means no time entries'
$oneEntryOnly = ConvertFrom-SHN7paceResponses -Responses @(@{ value = @($oneEntry) }) -Config $config -Date $date
$oneStatus = Get-SHNStatus -Date $date -AzureReachable $true -Breakdown @{
    'QPRK400.100' = $oneEntryOnly[0].DurationHours; 'QPRK403.100' = 0
} -CamisSubmitted $true -EntryCount 1
Assert-Equal $oneStatus.Code 'Complete' 'One 8-hour entry'
Assert-Equal $oneEntryOnly[0].DurationHours 8 'One-entry duration uses seconds-to-hours conversion'
Assert-Equal $oneStatus.Message 'Everything is complete! Your hours are registered in 7pace and submitted in Camis.' 'Submitted Camis completion message'

$multipleStatus = Get-SHNStatus -Date $date -AzureReachable $true `
    -Breakdown $oneReport.Breakdown -CamisSubmitted $false -EntryCount $oneReport.EntryCount
Assert-Equal $multipleStatus.TotalHours 8 'Multiple entries total 8 hours'
Assert-Equal $multipleStatus.Code 'CamisPending' 'Multiple 8-hour entries prompt for Camis'
Assert-Equal $multipleStatus.Message 'Your 7pace hours are complete, but your Camis hours have not been submitted yet.' 'Manual Camis pending notification text'
Assert-Equal $oneReport.Breakdown['QPRK400.100'] 5.5 'Work-order budget breakdown'
Assert-Equal $oneReport.Breakdown['QPRK403.100'] 2.5 'Second work-order budget breakdown'

$lowReportRecords = @($fixture.value[0], $fixture.value[1])
$lowReportRecords[0].PeriodLength = 7200
$lowReportRecords[1].PeriodLength = 12600
$lowEntries = ConvertFrom-SHN7paceResponses -Responses @(@{ value = $lowReportRecords }) -Config $config -Date $date
$lowBreakdown = @{ 'QPRK400.100' = 0.0; 'QPRK403.100' = 0.0 }
foreach ($entry in $lowEntries) { $lowBreakdown[$entry.WorkOrder] += $entry.DurationHours }
$lowStatus = Get-SHNStatus -Date $date -AzureReachable $true -Breakdown $lowBreakdown `
    -CamisSubmitted $false -EntryCount $lowEntries.Count
Assert-Equal $lowStatus.TotalHours 5.5 'Multiple entries below 8 hours'
Assert-Equal $lowStatus.RemainingHours 2.5 'Missing hours calculated from worklogs'
Assert-Equal $lowStatus.Code 'Incomplete' 'Partial worklog status'
Assert-Equal $lowStatus.Message 'You registered 5.5 of 8 hours in 7pace for 2026-12-03. You still need to register 2.5 hours and submit your hours in Camis.' 'Incomplete hours reminder with Camis pending'
$lowSubmitted = Get-SHNStatus -Date $date -AzureReachable $true -Breakdown $lowBreakdown `
    -CamisSubmitted $true -EntryCount $lowEntries.Count
Assert-Equal $lowSubmitted.Message 'You registered 5.5 of 8 hours in 7pace for 2026-12-03. You still need to register 2.5 hours in 7pace.' 'Submitted Camis suppresses Camis reminder while 7pace is incomplete'

$overStatus = Get-SHNStatus -Date $date -AzureReachable $true `
    -Breakdown @{ 'QPRK400.100' = 5; 'QPRK403.100' = 3.5 } `
    -CamisSubmitted $true -EntryCount 2
Assert-Equal $overStatus.Code 'OverTarget' 'Entries above 8 hours require review'
Assert-Equal $overStatus.Message 'You registered 8.5 hours in 7pace for 2026-12-03. Please verify the entries. Camis is marked submitted by manual confirmation.' 'Over-target status does not remind about already-submitted Camis'

$mixedUsers = @($fixture.value[0], $fixture.value[1])
$mixedUsers[1].User.Name = 'Another User'
$userEntries = ConvertFrom-SHN7paceResponses -Responses @(@{ value = $mixedUsers }) -Config $config -Date $date
Assert-Equal $userEntries.Count 1 'Entries belonging to another user are excluded'
Assert-Equal $userEntries[0].UserDisplayName $config.User "Current user's entry is retained"

$mixedDates = @($fixture.value[0], $fixture.value[1])
$mixedDates[1].WorklogDate.ShortDate = '2026-12-02'
$dateEntries = ConvertFrom-SHN7paceResponses -Responses @(@{ value = $mixedDates }) -Config $config -Date $date
Assert-Equal $dateEntries.Count 1 'Entries for another date are excluded'

$missingBudget = $fixture.value[0].Clone()
$missingBudget.Remove('Budget')
$missingBudget.Parent = @{
    System_Id = 105570; System_Title = 'Unknown parent'; System_WorkItemType = 'Epic'
}
$unmapped = ConvertFrom-SHN7paceResponses -Responses @(@{ value = @($missingBudget) }) -Config $config -Date $date
Assert-Equal $unmapped[0].WorkOrder 'Not available' 'Missing work-order details are represented'
Assert-Equal $unmapped[0].DurationHours 2 'Missing work-order details do not drop valid time'
Assert-Equal $unmapped[0].BudgetId $null 'Absent budget id is preserved as unavailable'
$unmappedReport = Get-SHN7paceReport -Config $config -Date $date -RequestHandler { param($uri) @{ value = @($missingBudget) } }
Assert-Equal $unmappedReport.Breakdown['Not available / unmapped'] 2 'Unmapped work-order time remains in the total breakdown'

$storyWithoutBudget = $fixture.value[0].Clone()
$storyWithoutBudget.Remove('Budget')
$storyMapping = ConvertFrom-SHN7paceResponses -Responses @(@{ value = @($storyWithoutBudget) }) -Config $config -Date $date
Assert-Equal $storyMapping[0].WorkOrder 'QPRK400.100' 'User Story parent maps to QPRK400.100 without a budget'
$incidentWithoutBudget = $fixture.value[2].Clone()
$incidentWithoutBudget.Remove('Budget')
$incidentMapping = ConvertFrom-SHN7paceResponses -Responses @(@{ value = @($incidentWithoutBudget) }) -Config $config -Date $date
Assert-Equal $incidentMapping[0].WorkOrder 'QPRK403.100' 'Incident parent maps to QPRK403.100 without a budget'

$schemaFailure = $false
try {
    ConvertFrom-SHN7paceResponses -Responses @(@{ items = @() }) -Config $config -Date $date | Out-Null
}
catch { $schemaFailure = $true }
Assert-Equal $schemaFailure $true 'Unexpected API schema is rejected'

$failureConfig = $config.Clone()
$failureConfig.DataSource = 'SevenPace'
$failureConfig.SevenPace.TokenEnvironmentVariable = ''
$failureConfig.SevenPace.CredentialTarget = "SHN-Test-NoToken-$([guid]::NewGuid())"
$missingToken = Invoke-SHNCheck -Config $failureConfig -Date $date
Assert-Equal $missingToken.Status.Code 'UnableToVerify' 'Missing Credential Manager token does not trigger a request'
$unauthorizedHandler = { param($uri) throw '401 Unauthorized' }
$unauthorized = Invoke-SHNCheck -Config $failureConfig -Date $date -RequestHandler $unauthorizedHandler
Assert-Equal $unauthorized.Status.Code 'UnableToVerify' 'Expired or invalid authentication is not reported as zero'
Assert-Equal $unauthorized.Status.TotalHours $null 'Authentication failure has no total'
$unavailableHandler = { param($uri) throw 'Connection refused' }
$unavailable = Invoke-SHNCheck -Config $failureConfig -Date $date -RequestHandler $unavailableHandler
Assert-Equal $unavailable.Status.Code 'UnableToVerify' 'Unavailable API is reported safely'
$schemaHandler = { param($uri) @{ notValue = @() } }
$schemaFailureResult = Invoke-SHNCheck -Config $failureConfig -Date $date -RequestHandler $schemaHandler
Assert-Equal $schemaFailureResult.Status.Code 'UnableToVerify' 'Schema drift is reported as an integration failure'
$apiFailureMessage = Get-SHNTestNotificationMessage -Status $unavailable.Status
Assert-Equal $apiFailureMessage 'Unable to verify your 7pace hours. Check the API configuration, authentication, permissions, and connection.' 'API failure notification text'

$weekend = Get-SHNStatus -Date ([datetime]'2026-12-05') -AzureReachable $true `
    -Breakdown @{} -CamisSubmitted $false -EntryCount 0
Assert-Equal $weekend.Code 'Weekend' 'Weekend is excluded from scheduled reminders'

$runtime = Join-Path $env:LOCALAPPDATA 'SubmittingHoursNotifier'
$stateFile = Join-Path $runtime 'state.json'
$backup = if (Test-Path $stateFile) { Get-Content $stateFile -Raw } else { $null }
try {
    if (Test-Path $stateFile) { Remove-Item $stateFile -Force }
    $legacy = @{
        CamisSubmittedDate = '2026-12-03'
        LastNotifiedDate = ''
        LastNotifiedStatus = ''
        LastCheck = ''
    } | ConvertTo-Json
    Set-Content -LiteralPath $stateFile -Value $legacy -Encoding utf8
    $migrated = Get-SHNState
    Assert-Equal (Get-SHNManualCamisStatus -State $migrated -Date $date).Submitted $true 'Previous Camis confirmation migrates'
    Remove-Item -LiteralPath $stateFile -Force

    $submittedCamis = Set-SHNCamisSubmitted -Date $date
    $submittedState = Get-SHNState
    $confirmedAt = $submittedState.CamisStatusByDate['2026-12-03'].ConfirmedAt
    Assert-Equal $submittedCamis.Submitted $true 'Manual Camis status can be set to Submitted'
    Assert-Equal ([bool]$confirmedAt) $true 'Camis confirmation timestamp is stored'
    Assert-Equal (Get-SHNManualCamisStatus -State $submittedState -Date $date.AddDays(1)).Submitted $false 'Camis status is stored per date'
    $notSubmitted = Set-SHNCamisNotSubmitted -Date $date
    $notSubmittedRecord = (Get-SHNState).CamisStatusByDate['2026-12-03']
    Assert-Equal $notSubmitted.Status 'Not Submitted' 'Manual Camis status can be reset'
    Assert-Equal $notSubmittedRecord.ConfirmedAt '' 'Reset removes the previous confirmation timestamp'

    $notifications = [pscustomobject]@{ Count = 0 }
    $handler = { param($title, $message) $notifications.Count++ }.GetNewClosure()
    $mockConfig = $config.Clone()
    $mockConfig.Mock.AzureHours['QPRK400.100'] = 8
    $mockConfig.Mock.AzureHours['QPRK403.100'] = 0
    Set-SHNCamisNotSubmitted -Date $date | Out-Null
    Invoke-SHNCheck -Config $mockConfig -Date $date -Notify -NotificationHandler $handler | Out-Null
    Invoke-SHNCheck -Config $mockConfig -Date $date -Notify -NotificationHandler $handler | Out-Null
    Assert-Equal $notifications.Count 1 'Duplicate date and status do not notify twice'
    Set-SHNCamisSubmitted -Date $date | Out-Null
    Invoke-SHNCheck -Config $mockConfig -Date $date -Notify -NotificationHandler $handler | Out-Null
    Assert-Equal $notifications.Count 2 'Submitted Camis changes the status and permits a new notification'
    Set-SHNCamisNotSubmitted -Date $date | Out-Null
    Invoke-SHNCheck -Config $mockConfig -Date $date -Notify -NotificationHandler $handler | Out-Null
    Assert-Equal $notifications.Count 3 'Resetting Camis re-enables its reminder for the date'
    $mockConfig.Mock.AzureHours['QPRK400.100'] = 7
    Invoke-SHNCheck -Config $mockConfig -Date $date -Notify -NotificationHandler $handler | Out-Null
    Assert-Equal $notifications.Count 4 'Changed 7pace status can notify on the same date'
}
finally {
    if ($null -ne $backup) { Set-Content -LiteralPath $stateFile -Value $backup -Encoding utf8 }
    elseif (Test-Path $stateFile) { Remove-Item -LiteralPath $stateFile -Force }
}

Write-Host "`n$script:passed passed; $script:failed failed."
if ($script:failed -gt 0) { exit 1 }

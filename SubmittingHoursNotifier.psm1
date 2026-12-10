Set-StrictMode -Version Latest

function Get-SHNRuntimeDirectory {
    $directory = Join-Path $env:LOCALAPPDATA 'SubmittingHoursNotifier'
    if (-not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }
    return $directory
}

function Get-SHNStatePath {
    Join-Path (Get-SHNRuntimeDirectory) 'state.json'
}

function Get-SHNState {
    $path = Get-SHNStatePath
    if (Test-Path -LiteralPath $path) {
        try {
            $state = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable
            foreach ($key in @('CamisSubmittedDate', 'LastNotifiedDate', 'LastNotifiedStatus', 'LastCheck')) {
                if (-not $state.Contains($key)) { $state[$key] = '' }
            }
            if (-not $state.Contains('CamisStatusByDate')) { $state.CamisStatusByDate = @{} }
            if ($state.CamisSubmittedDate -and
                -not $state.CamisStatusByDate.Contains($state.CamisSubmittedDate)) {
                $state.CamisStatusByDate[$state.CamisSubmittedDate] = @{
                    Status = 'Submitted'
                    ConfirmedAt = ''
                }
            }
            return $state
        }
        catch {
            throw "Could not read notifier state at '$path': $($_.Exception.Message)"
        }
    }
    return @{
        CamisSubmittedDate = ''
        CamisStatusByDate = @{}
        LastNotifiedDate = ''
        LastNotifiedStatus = ''
        LastCheck = ''
    }
}

function Save-SHNState {
    param([Parameter(Mandatory)][hashtable]$State)

    $path = Get-SHNStatePath
    $temporaryPath = "$path.tmp"
    $State | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $temporaryPath -Encoding utf8
    Move-Item -LiteralPath $temporaryPath -Destination $path -Force
}

function Get-SHNSecret {
    param(
        [string]$TokenEnvironmentVariable,
        [string]$CredentialTarget
    )
    if ($TokenEnvironmentVariable) {
        $environmentSecret = [Environment]::GetEnvironmentVariable($TokenEnvironmentVariable)
        if ($environmentSecret) { return $environmentSecret }
    }
    if (-not $CredentialTarget) { return $null }

    if (-not ('SubmittingHoursNotifier.CredentialReader' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace SubmittingHoursNotifier {
    public static class CredentialReader {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct CREDENTIAL {
            public uint Flags;
            public uint Type;
            public IntPtr TargetName;
            public IntPtr Comment;
            public long LastWritten;
            public uint CredentialBlobSize;
            public IntPtr CredentialBlob;
            public uint Persist;
            public uint AttributeCount;
            public IntPtr Attributes;
            public IntPtr TargetAlias;
            public IntPtr UserName;
        }
        [DllImport("advapi32.dll", EntryPoint = "CredReadW", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern bool CredRead(string target, uint type, uint flags, out IntPtr credential);
        [DllImport("advapi32.dll", SetLastError = false)]
        private static extern void CredFree(IntPtr buffer);
        public static string ReadGenericSecret(string target) {
            IntPtr buffer;
            if (!CredRead(target, 1, 0, out buffer)) return null;
            try {
                CREDENTIAL credential = (CREDENTIAL)Marshal.PtrToStructure(buffer, typeof(CREDENTIAL));
                if (credential.CredentialBlob == IntPtr.Zero || credential.CredentialBlobSize == 0) return null;
                return Marshal.PtrToStringUni(credential.CredentialBlob, (int)credential.CredentialBlobSize / 2);
            } finally { CredFree(buffer); }
        }
    }
}
'@
    }
    return [SubmittingHoursNotifier.CredentialReader]::ReadGenericSecret($CredentialTarget)
}

function Invoke-SHNConfiguredRequest {
    param(
        [Parameter(Mandatory)][string]$Uri,
        [string]$Method = 'GET',
        [string]$TokenEnvironmentVariable = '',
        [string]$CredentialTarget = '',
        [int]$TimeoutSeconds = 20,
        $Body
    )
    if (-not $Uri) { throw 'No endpoint URL is configured.' }
    $headers = @{}
    $secret = Get-SHNSecret -TokenEnvironmentVariable $TokenEnvironmentVariable -CredentialTarget $CredentialTarget
    if ($secret) { $headers.Authorization = "Bearer $secret" }
    $parameters = @{
        Uri = $Uri
        Method = $Method
        Headers = $headers
        TimeoutSec = $TimeoutSeconds
        ErrorAction = 'Stop'
    }
    if ($null -ne $Body) {
        $parameters.ContentType = 'application/json'
        $parameters.Body = $Body | ConvertTo-Json -Depth 10 -Compress
    }
    Invoke-RestMethod @parameters
}

function Find-SHNMember {
    param($InputObject, [Parameter(Mandatory)][string]$Name)

    if ($null -eq $InputObject) {
        return [pscustomobject]@{ Found = $false; Value = $null }
    }
    if ($InputObject -is [System.Collections.IDictionary]) {
        foreach ($key in $InputObject.Keys) {
            if ([string]$key -ieq $Name) {
                return [pscustomobject]@{ Found = $true; Value = $InputObject[$key] }
            }
        }
    }
    else {
        $property = $InputObject.PSObject.Properties | Where-Object Name -IEQ $Name | Select-Object -First 1
        if ($property) {
            return [pscustomobject]@{ Found = $true; Value = $property.Value }
        }
    }
    return [pscustomobject]@{ Found = $false; Value = $null }
}

function Get-SHN7paceWorklogPages {
    param(
        [Parameter(Mandatory)]$Config,
        [Parameter(Mandatory)][datetime]$Date,
        [scriptblock]$RequestHandler
    )
    $baseUrl = [string]$Config.SevenPace.BaseUrl
    $baseUri = $null
    if (-not [uri]::TryCreate($baseUrl, [UriKind]::Absolute, [ref]$baseUri) -or
        $baseUri.Scheme -ne 'https' -or $baseUri.UserInfo -or $baseUri.AbsolutePath.Trim('/') -ne '') {
        throw 'SevenPace.BaseUrl must be the HTTPS organization host from 7pace Settings.'
    }

    $token = $null
    if (-not $RequestHandler) {
        $token = Get-SHNSecret -TokenEnvironmentVariable $Config.SevenPace.TokenEnvironmentVariable `
            -CredentialTarget $Config.SevenPace.CredentialTarget
        if (-not $token) {
            throw 'No 7pace API token was found in the configured environment variable or Windows Credential Manager target.'
        }
    }

    $startLocal = $Date.Date
    $endLocal = $startLocal.AddDays(1)
    $startUtc = [DateTimeOffset]::new($startLocal, [TimeZoneInfo]::Local.GetUtcOffset($startLocal)).ToUniversalTime()
    $endUtc = [DateTimeOffset]::new($endLocal, [TimeZoneInfo]::Local.GetUtcOffset($endLocal)).ToUniversalTime()
    $worklogFilter = "Timestamp ge $($startUtc.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")) and Timestamp lt $($endUtc.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'"))"
    $workItemFilter = "System_TeamProject eq '$($Config.Project)'"
    $query = 'prefilter=Me&worklogsFilter={0}&workItemsFilter={1}&%24expand=Parent' -f `
        [uri]::EscapeDataString($worklogFilter), [uri]::EscapeDataString($workItemFilter)
    $requestUri = [uri]::new($baseUri, "api/odata/$($Config.SevenPace.ApiVersion)/workLogsWorkItems?$query")
    $headers = @{}
    if ($token) { $headers.Authorization = "Bearer $token" }
    $pages = [System.Collections.Generic.List[object]]::new()
    $visited = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

    while ($null -ne $requestUri) {
        if (-not $visited.Add($requestUri.AbsoluteUri)) {
            throw '7pace returned a repeated pagination link.'
        }
        if ($RequestHandler) {
            $response = & $RequestHandler $requestUri.AbsoluteUri
        }
        else {
            $response = Invoke-RestMethod -Uri $requestUri.AbsoluteUri -Method Get -Headers $headers `
                -TimeoutSec ([int]$Config.SevenPace.TimeoutSeconds) -ErrorAction Stop
        }
        $pages.Add($response)
        $nextLink = (Find-SHNMember -InputObject $response -Name '@odata.nextLink').Value
        if ([string]::IsNullOrWhiteSpace([string]$nextLink)) {
            $requestUri = $null
            continue
        }
        $nextUri = [uri]::new($baseUri, [string]$nextLink)
        if ($nextUri.Scheme -ne $baseUri.Scheme -or $nextUri.Authority -ne $baseUri.Authority -or $nextUri.UserInfo) {
            throw '7pace returned a pagination link outside the configured API host.'
        }
        $requestUri = $nextUri
    }
    return $pages.ToArray()
}

function ConvertFrom-SHN7paceResponses {
    param(
        [Parameter(Mandatory)][object[]]$Responses,
        [Parameter(Mandatory)]$Config,
        [Parameter(Mandatory)][datetime]$Date
    )

    $entries = [System.Collections.Generic.List[object]]::new()
    foreach ($response in $Responses) {
        $errorResult = Find-SHNMember -InputObject $response -Name 'error'
        if ($errorResult.Found -and $null -ne $errorResult.Value) {
            throw '7pace returned an API error response.'
        }
        $valueResult = Find-SHNMember -InputObject $response -Name 'value'
        if (-not $valueResult.Found -or $null -eq $valueResult.Value) {
            throw '7pace response schema is missing the OData value array.'
        }

        foreach ($record in $valueResult.Value) {
            $userResult = Find-SHNMember -InputObject $record -Name 'User'
            $userNameResult = if ($userResult.Found) { Find-SHNMember -InputObject $userResult.Value -Name 'Name' } else { $null }
            if (-not $userResult.Found -or -not $userNameResult.Found -or
                [string]::IsNullOrWhiteSpace([string]$userNameResult.Value)) {
                throw '7pace response schema is missing the worklog user name.'
            }
            if ([string]$userNameResult.Value -ine [string]$Config.User) { continue }

            $workItemResult = Find-SHNMember -InputObject $record -Name 'WorkItem'
            if (-not $workItemResult.Found -or $null -eq $workItemResult.Value) { continue }
            $workItem = $workItemResult.Value
            $projectResult = Find-SHNMember -InputObject $workItem -Name 'System_TeamProject'
            if (-not $projectResult.Found) {
                throw '7pace response schema is missing WorkItem.System_TeamProject.'
            }
            if ([string]$projectResult.Value -ine [string]$Config.Project) { continue }

            $dateResult = Find-SHNMember -InputObject $record -Name 'WorklogDate'
            $entryDate = $null
            if ($dateResult.Found -and $null -ne $dateResult.Value) {
                $shortDate = Find-SHNMember -InputObject $dateResult.Value -Name 'ShortDate'
                if ($shortDate.Found -and -not [string]::IsNullOrWhiteSpace([string]$shortDate.Value)) {
                    $entryDate = [datetime]::ParseExact(
                        [string]$shortDate.Value, 'yyyy-MM-dd',
                        [Globalization.CultureInfo]::InvariantCulture
                    ).Date
                }
            }
            if ($null -eq $entryDate) {
                $timestamp = Find-SHNMember -InputObject $record -Name 'Timestamp'
                if (-not $timestamp.Found -or $null -eq $timestamp.Value) {
                    throw '7pace response schema is missing the worklog registration date.'
                }
                $entryDate = ([DateTimeOffset]::Parse(
                    [string]$timestamp.Value, [Globalization.CultureInfo]::InvariantCulture
                )).ToLocalTime().Date
            }
            if ($entryDate -ne $Date.Date) { continue }

            $lengthResult = Find-SHNMember -InputObject $record -Name 'PeriodLength'
            $lengthSeconds = 0L
            if (-not $lengthResult.Found -or
                -not [long]::TryParse([string]$lengthResult.Value, [ref]$lengthSeconds) -or
                $lengthSeconds -lt 0) {
                throw '7pace response schema has a missing or invalid PeriodLength.'
            }

            $workItemId = (Find-SHNMember -InputObject $workItem -Name 'System_Id').Value
            if ($null -eq $workItemId) { $workItemId = (Find-SHNMember -InputObject $record -Name 'WorkItemId').Value }
            $title = (Find-SHNMember -InputObject $workItem -Name 'System_Title').Value
            $type = (Find-SHNMember -InputObject $workItem -Name 'System_WorkItemType').Value
            $parentResult = Find-SHNMember -InputObject $record -Name 'Parent'
            $parentId = if ($parentResult.Found) { (Find-SHNMember -InputObject $parentResult.Value -Name 'System_Id').Value } else { $null }
            $parentTitle = if ($parentResult.Found) { (Find-SHNMember -InputObject $parentResult.Value -Name 'System_Title').Value } else { $null }
            $parentType = if ($parentResult.Found) { (Find-SHNMember -InputObject $parentResult.Value -Name 'System_WorkItemType').Value } else { $null }
            $budgetResult = Find-SHNMember -InputObject $record -Name 'Budget'
            $budgetName = if ($budgetResult.Found -and $null -ne $budgetResult.Value) {
                (Find-SHNMember -InputObject $budgetResult.Value -Name 'BudgetName').Value
            }
            else { $null }
            $workOrder = $null
            if ($parentType -and $Config.WorkOrderMapping.ParentTypeToWorkOrder.Contains([string]$parentType)) {
                $workOrder = [string]$Config.WorkOrderMapping.ParentTypeToWorkOrder[[string]$parentType]
            }
            if (-not $workOrder -and $budgetName -and
                @($Config.WorkOrders | Where-Object { $_.Id -ieq [string]$budgetName }).Count -gt 0) {
                $workOrder = [string]$budgetName
            }
            $budgetId = (Find-SHNMember -InputObject $record -Name 'BudgetId').Value
            $budgetAssignmentType = (Find-SHNMember -InputObject $record -Name 'BudgetAssignmentType').Value
            $worklogId = (Find-SHNMember -InputObject $record -Name 'Id').Value
            $userId = (Find-SHNMember -InputObject $userResult.Value -Name 'Id').Value
            $entries.Add([pscustomobject]@{
                WorklogId = [string]$worklogId
                UserId = [string]$userId
                UserDisplayName = [string]$userNameResult.Value
                RegistrationDate = $entryDate.ToString('yyyy-MM-dd')
                DurationSeconds = $lengthSeconds
                DurationHours = $lengthSeconds / 3600.0
                WorkItemId = [string]$workItemId
                Title = if ($title) { [string]$title } else { 'Not available' }
                Type = if ($type) { [string]$type } else { 'Not available' }
                ParentId = if ($parentId) { [string]$parentId } else { 'Not available' }
                ParentTitle = if ($parentTitle) { [string]$parentTitle } else { 'Not available' }
                ParentType = if ($parentType) { [string]$parentType } else { 'Not available' }
                Project = [string]$projectResult.Value
                WorkOrder = if ($workOrder) { $workOrder } else { 'Not available' }
                BudgetName = if ($budgetName) { [string]$budgetName } else { $null }
                BudgetId = $budgetId
                BudgetAssignmentType = $budgetAssignmentType
            })
        }
    }
    return $entries.ToArray()
}

function Get-SHN7paceReport {
    param(
        [Parameter(Mandatory)]$Config,
        [datetime]$Date = (Get-Date),
        [scriptblock]$RequestHandler
    )
    $pages = Get-SHN7paceWorklogPages -Config $Config -Date $Date -RequestHandler $RequestHandler
    $entries = @(ConvertFrom-SHN7paceResponses -Responses $pages -Config $Config -Date $Date)
    $breakdown = @{}
    foreach ($order in $Config.WorkOrders) { $breakdown[$order.Id] = 0.0 }
    foreach ($entry in $entries) {
        if ($breakdown.ContainsKey($entry.WorkOrder)) {
            $breakdown[$entry.WorkOrder] += [double]$entry.DurationHours
        }
        else {
            if (-not $breakdown.ContainsKey('Not available / unmapped')) {
                $breakdown['Not available / unmapped'] = 0.0
            }
            $breakdown['Not available / unmapped'] += [double]$entry.DurationHours
        }
    }
    return [pscustomobject]@{
        Reachable = $true
        Breakdown = $breakdown
        Entries = $entries
        EntryCount = $entries.Count
        Source = '7pace'
    }
}

function Get-SHNHoursData {
    param(
        [Parameter(Mandatory)]$Config,
        [datetime]$Date = (Get-Date),
        [scriptblock]$RequestHandler
    )
    if ($Config.DataSource -eq 'Mock') {
        $mockHours = @{}
        $entries = [System.Collections.Generic.List[object]]::new()
        foreach ($order in $Config.WorkOrders) {
            if (-not $Config.Mock.AzureHours.Contains($order.Id)) {
                throw "No mock hours are configured for work order '$($order.Id)'."
            }
            $hours = 0.0
            if (-not [double]::TryParse([string]$Config.Mock.AzureHours[$order.Id], [ref]$hours) -or $hours -lt 0) {
                throw "Mock hours for '$($order.Id)' must be a non-negative number."
            }
            $mockHours[$order.Id] = $hours
            if ($hours -gt 0) {
                $entries.Add([pscustomobject]@{
                    WorklogId = "MOCK-$($order.Id)"
                    UserId = 'MOCK'
                    UserDisplayName = [string]$Config.User
                    RegistrationDate = $Date.ToString('yyyy-MM-dd')
                    DurationSeconds = [long][math]::Round($hours * 3600)
                    DurationHours = $hours
                    WorkItemId = 'Mock'
                    Title = 'Mock entry'
                    Type = 'Mock'
                    Project = [string]$Config.Project
                    WorkOrder = [string]$order.Id
                })
            }
        }
        return [pscustomobject]@{
            Reachable = $true; Breakdown = $mockHours; Entries = $entries.ToArray()
            EntryCount = $entries.Count; Source = 'Mock'
        }
    }
    if ($Config.DataSource -eq 'SevenPace') {
        return Get-SHN7paceReport -Config $Config -Date $Date -RequestHandler $RequestHandler
    }
    else {
        throw "Unsupported DataSource '$($Config.DataSource)'."
    }
}

function Get-SHNManualCamisStatus {
    param(
        [Parameter(Mandatory)][hashtable]$State,
        [datetime]$Date = (Get-Date)
    )
    $dateKey = $Date.ToString('yyyy-MM-dd')
    if ($State.CamisStatusByDate.Contains($dateKey)) {
        $record = $State.CamisStatusByDate[$dateKey]
        if ($record.Status -eq 'Submitted') {
            return [pscustomobject]@{
                Status = 'Submitted'
                Submitted = $true
                ConfirmedAt = [string]$record.ConfirmedAt
                IsManual = $true
            }
        }
        if ($record.Status -ne 'Not Submitted') {
            throw "Unknown stored Camis status for $dateKey."
        }
    }
    return [pscustomobject]@{
        Status = 'Not Submitted'
        Submitted = $false
        ConfirmedAt = ''
        IsManual = $true
    }
}

function Get-SHNStatus {
    param(
        [Parameter(Mandatory)][datetime]$Date,
        [Parameter(Mandatory)][bool]$AzureReachable,
        [hashtable]$Breakdown = @{},
        [Parameter(Mandatory)][bool]$CamisSubmitted,
        [double]$RequiredHours = 8,
        [int]$EntryCount = -1,
        [string]$UserName = 'Alexandru Ioan Anghel'
    )
    if (-not $AzureReachable) {
        return [pscustomobject]@{
            Code = 'UnableToVerify'
            Message = 'Unable to verify your 7pace hours. Check the API configuration, authentication, permissions, and connection.'
            TotalHours = $null; RemainingHours = $null; CamisSubmitted = $false
        }
    }

    $total = 0.0
    foreach ($hours in $Breakdown.Values) { $total += [double]$hours }
    $remaining = [math]::Max(0.0, $RequiredHours - $total)
    if ($EntryCount -lt 0) { $EntryCount = if ($total -gt 0) { 1 } else { 0 } }
    $totalText = $total.ToString('0.####', [Globalization.CultureInfo]::InvariantCulture)
    $requiredText = $RequiredHours.ToString('0.####', [Globalization.CultureInfo]::InvariantCulture)
    $remainingText = $remaining.ToString('0.####', [Globalization.CultureInfo]::InvariantCulture)
    $dateText = $Date.ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)

    if ($Date.DayOfWeek -in @([DayOfWeek]::Saturday, [DayOfWeek]::Sunday)) {
        $code = 'Weekend'
        $message = 'No time registration reminder is scheduled for weekends.'
    }
    elseif ($EntryCount -eq 0) {
        $code = 'NoEntries'
        if ($CamisSubmitted) {
            $message = "No 7pace working time was found for $dateText. Please register your $requiredText working hours."
        }
        else {
            $message = "No 7pace working time was found for $dateText. Please register your $requiredText working hours and submit them in Camis."
        }
    }
    elseif ($total -gt $RequiredHours) {
        $code = 'OverTarget'
        if ($CamisSubmitted) {
            $message = "You registered $totalText hours in 7pace for $dateText. Please verify the entries. Camis is marked submitted by manual confirmation."
        }
        else {
            $message = "You registered $totalText hours in 7pace for $dateText. Please verify the entries before completing your Camis submission."
        }
    }
    elseif ($total -lt $RequiredHours) {
        $code = 'Incomplete'
        if ($CamisSubmitted) {
            $message = "You registered $totalText of $requiredText hours in 7pace for $dateText. You still need to register $remainingText hours in 7pace."
        }
        else {
            $message = "You registered $totalText of $requiredText hours in 7pace for $dateText. You still need to register $remainingText hours and submit your hours in Camis."
        }
    }
    elseif (-not $CamisSubmitted) {
        $code = 'CamisPending'
        $message = 'Your 7pace hours are complete, but your Camis hours have not been submitted yet.'
    }
    else {
        $code = 'Complete'
        $message = 'Everything is complete! Your hours are registered in 7pace and submitted in Camis.'
    }
    return [pscustomobject]@{
        Code = $code; Message = $message; TotalHours = $total
        RemainingHours = $remaining; CamisSubmitted = $CamisSubmitted; EntryCount = $EntryCount
    }
}

function Get-SHNTestNotificationMessage {
    param([Parameter(Mandatory)]$Status, [double]$RequiredHours = 8)
    return $Status.Message
}

function Send-SHNNotification {
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Message,
        [switch]$Test
    )
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $icon = New-Object System.Windows.Forms.NotifyIcon
    $icon.Icon = [System.Drawing.SystemIcons]::Information
    $icon.Visible = $true
    $icon.BalloonTipTitle = $Title
    $icon.BalloonTipText = $Message
    $icon.BalloonTipIcon = [System.Windows.Forms.ToolTipIcon]::Info
    $icon.ShowBalloonTip(10000)
    Start-Sleep -Milliseconds 500
    $icon.Dispose()
}

function Send-SHNOptionalIntegrations {
    param([Parameter(Mandatory)]$Config, [Parameter(Mandatory)]$Status)
    foreach ($name in @('Outlook', 'Teams')) {
        $integration = $Config.Integrations.$name
        if (-not $integration.Enabled) { continue }
        Invoke-SHNConfiguredRequest -Uri $integration.Endpoint -Method 'POST' `
            -TokenEnvironmentVariable $integration.TokenEnvironmentVariable `
            -CredentialTarget $integration.CredentialTarget `
            -Body @{ title = 'Submitting Hours Notifier'; message = $Status.Message } | Out-Null
    }
}

function Invoke-SHNCheck {
    param(
        [Parameter(Mandatory)]$Config,
        [datetime]$Date = (Get-Date),
        [switch]$Notify,
        [switch]$ForceNotification,
        [scriptblock]$NotificationHandler,
        [scriptblock]$RequestHandler
    )
    $mutex = New-Object System.Threading.Mutex($false, 'Local\SubmittingHoursNotifier-Check')
    $ownsMutex = $false
    try {
        try { $ownsMutex = $mutex.WaitOne([TimeSpan]::FromMinutes(2)) }
        catch [System.Threading.AbandonedMutexException] { $ownsMutex = $true }
        if (-not $ownsMutex) { throw 'Timed out waiting for another notifier check to finish.' }

        $state = Get-SHNState
        $hoursData = $null
        $integrationError = $null
        $camisState = Get-SHNManualCamisStatus -State $state -Date $Date
        $camisSubmitted = $camisState.Submitted
        try { $hoursData = Get-SHNHoursData -Config $Config -Date $Date -RequestHandler $RequestHandler }
        catch { $integrationError = $_.Exception.Message }

        $reachable = ($null -ne $hoursData -and $null -eq $integrationError)
        $breakdown = if ($reachable) { $hoursData.Breakdown } else { @{} }
        $entries = if ($reachable) { @($hoursData.Entries) } else { @() }
        $entryCount = if ($reachable) { [int]$hoursData.EntryCount } else { 0 }
        $status = Get-SHNStatus -Date $Date -AzureReachable $reachable `
            -Breakdown $breakdown -CamisSubmitted $camisSubmitted `
            -RequiredHours ([double]$Config.RequiredHours) -EntryCount $entryCount -UserName ([string]$Config.User)
        $state.LastCheck = (Get-Date).ToString('o')
        $notificationStatus = '{0}|Camis={1}' -f $status.Code, [bool]$status.CamisSubmitted
        $sameStatusAlreadyNotified = $state.LastNotifiedStatus -eq $notificationStatus -or
            $state.LastNotifiedStatus -eq $status.Code

        $shouldNotify = $ForceNotification -or (
            $Notify -and $status.Code -ne 'Weekend' -and
            -not ($state.LastNotifiedDate -eq $Date.ToString('yyyy-MM-dd') -and $sameStatusAlreadyNotified)
        )
        if ($shouldNotify) {
            $handler = if ($NotificationHandler) { $NotificationHandler } else { { param($title, $message) Send-SHNNotification -Title $title -Message $message } }
            & $handler 'Submitting Hours Notifier' $status.Message
            $state.LastNotifiedDate = $Date.ToString('yyyy-MM-dd')
            $state.LastNotifiedStatus = $notificationStatus
            try { Send-SHNOptionalIntegrations -Config $Config -Status $status }
            catch { Write-Warning "Optional integration failed: $($_.Exception.Message)" }
        }
        Save-SHNState -State $state
        return [pscustomobject]@{
            Status = $status
            CamisState = $camisState
            Breakdown = $breakdown
            Entries = $entries
            IntegrationError = $integrationError
            LastCheck = $state.LastCheck
            State = $state
        }
    }
    finally {
        if ($ownsMutex) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Set-SHNManualCamisStatus {
    param(
        [Parameter(Mandatory)][ValidateSet('Submitted', 'Not Submitted')][string]$Status,
        [datetime]$Date = (Get-Date)
    )
    $mutex = New-Object System.Threading.Mutex($false, 'Local\SubmittingHoursNotifier-Check')
    $ownsMutex = $false
    try {
        try { $ownsMutex = $mutex.WaitOne([TimeSpan]::FromMinutes(2)) }
        catch [System.Threading.AbandonedMutexException] { $ownsMutex = $true }
        if (-not $ownsMutex) { throw 'Timed out waiting for another notifier check to finish.' }

        $state = Get-SHNState
        $dateKey = $Date.ToString('yyyy-MM-dd')
        $confirmationTime = if ($Status -eq 'Submitted') { (Get-Date).ToString('o') } else { '' }
        $state.CamisStatusByDate[$dateKey] = @{
            Status = $Status
            ConfirmedAt = $confirmationTime
        }
        if ($Status -eq 'Submitted') {
            $state.CamisSubmittedDate = $dateKey
        }
        elseif ($state.CamisSubmittedDate -eq $dateKey) {
            $state.CamisSubmittedDate = ''
        }
        Save-SHNState -State $state
        return Get-SHNManualCamisStatus -State $state -Date $Date
    }
    finally {
        if ($ownsMutex) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Set-SHNCamisSubmitted {
    param([datetime]$Date = (Get-Date))
    Set-SHNManualCamisStatus -Status 'Submitted' -Date $Date
}

function Set-SHNCamisNotSubmitted {
    param([datetime]$Date = (Get-Date))
    Set-SHNManualCamisStatus -Status 'Not Submitted' -Date $Date
}

Export-ModuleMember -Function Get-SHNStatus, Get-SHNTestNotificationMessage, Get-SHN7paceReport, ConvertFrom-SHN7paceResponses, Invoke-SHNCheck, Set-SHNCamisSubmitted, Set-SHNCamisNotSubmitted, Get-SHNManualCamisStatus, Get-SHNState, Get-SHNStatePath, Send-SHNNotification

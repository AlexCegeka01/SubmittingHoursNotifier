[CmdletBinding()]
param(
    [ValidateSet('Gui', 'Check', 'TestNotification')]
    [string]$Mode = 'Gui',
    [string]$ConfigPath = (Join-Path $PSScriptRoot 'config.json')
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'SubmittingHoursNotifier.psm1') -Force

if (-not (Test-Path -LiteralPath $ConfigPath)) {
    throw "Configuration file not found: $ConfigPath. Run Install.ps1 first."
}
$config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json -AsHashtable

if ($Mode -eq 'Check') {
    $result = Invoke-SHNCheck -Config $config -Notify
    if ($result.IntegrationError) { Write-Warning $result.Status.Message }
    exit 0
}
if ($Mode -eq 'TestNotification') {
    $result = Invoke-SHNCheck -Config $config
    $message = Get-SHNTestNotificationMessage -Status $result.Status -RequiredHours ([double]$config.RequiredHours)
    Send-SHNNotification -Title 'Submitting Hours Notifier' -Message $message
    exit 0
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$form = New-Object System.Windows.Forms.Form
$form.Text = 'Submitting Hours Notifier'
$form.Size = New-Object System.Drawing.Size(980, 650)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false

$grid = New-Object System.Windows.Forms.TableLayoutPanel
$grid.Dock = 'Fill'
$grid.Padding = New-Object System.Windows.Forms.Padding(18)
$grid.ColumnCount = 2
$grid.RowCount = 9
$grid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 24)))
$grid.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 76)))
for ($i = 0; $i -lt 7; $i++) {
    $grid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 40)))
}
$grid.RowStyles[4].Height = 58
$grid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 190)))
$grid.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
$form.Controls.Add($grid)

$fields = @{}
$labels = @(
    @{ Key = 'Date'; Text = 'Date' },
    @{ Key = 'AzureHours'; Text = '7pace hours' },
    @{ Key = 'Remaining'; Text = 'Remaining hours' },
    @{ Key = 'Breakdown'; Text = 'Work-order breakdown' },
    @{ Key = 'Camis'; Text = 'Camis status (manual confirmation)' },
    @{ Key = 'LastCheck'; Text = 'Last check' },
    @{ Key = 'Result'; Text = 'Status' }
)
for ($i = 0; $i -lt $labels.Count; $i++) {
    $caption = New-Object System.Windows.Forms.Label
    $caption.Text = $labels[$i].Text
    $caption.AutoSize = $true
    $caption.Anchor = 'Left'
    if ($labels[$i].Key -eq 'Date') {
        $value = New-Object System.Windows.Forms.DateTimePicker
        $value.Format = [System.Windows.Forms.DateTimePickerFormat]::Long
        $value.Value = (Get-Date).Date
        $value.Width = 280
    }
    else {
        $value = New-Object System.Windows.Forms.Label
        $value.AutoSize = $true
        $value.Anchor = 'Left'
        $value.MaximumSize = New-Object System.Drawing.Size(720, 0)
    }
    $grid.Controls.Add($caption, 0, $i)
    $grid.Controls.Add($value, 1, $i)
    $fields[$labels[$i].Key] = $value
}

$entriesLabel = New-Object System.Windows.Forms.Label
$entriesLabel.Text = '7pace entries'
$entriesLabel.AutoSize = $true
$entriesLabel.Anchor = 'Left,Top'
$grid.Controls.Add($entriesLabel, 0, 7)
$entriesGrid = New-Object System.Windows.Forms.DataGridView
$entriesGrid.Dock = 'Fill'
$entriesGrid.ReadOnly = $true
$entriesGrid.AllowUserToAddRows = $false
$entriesGrid.AllowUserToDeleteRows = $false
$entriesGrid.AllowUserToResizeRows = $false
$entriesGrid.RowHeadersVisible = $false
$entriesGrid.AutoSizeColumnsMode = 'Fill'
$entriesGrid.SelectionMode = 'FullRowSelect'
foreach ($column in @(
    @{ Name = 'RegistrationDate'; Header = 'Date' },
    @{ Name = 'Duration'; Header = 'Hours' },
    @{ Name = 'WorkItemId'; Header = 'Work Item' },
    @{ Name = 'Title'; Header = 'Title' },
    @{ Name = 'Type'; Header = 'Type' },
    @{ Name = 'ParentType'; Header = 'Parent Type' },
    @{ Name = 'WorkOrder'; Header = 'Work Order' }
)) {
    [void]$entriesGrid.Columns.Add($column.Name, $column.Header)
}
$grid.Controls.Add($entriesGrid, 1, 7)

$buttons = New-Object System.Windows.Forms.FlowLayoutPanel
$buttons.Dock = 'Fill'
$buttons.AutoSize = $true
$buttons.WrapContents = $true
$checkButton = New-Object System.Windows.Forms.Button
$checkButton.Text = 'Check Now'
$checkButton.AutoSize = $true
$markButton = New-Object System.Windows.Forms.Button
$markButton.Text = 'Mark as submitted in Camis'
$markButton.AutoSize = $true
$markButton.FlatStyle = 'Flat'
$markButton.BackColor = [System.Drawing.Color]::ForestGreen
$markButton.ForeColor = [System.Drawing.Color]::White
$markNotButton = New-Object System.Windows.Forms.Button
$markNotButton.Text = 'Mark as NOT submitted in Camis'
$markNotButton.AutoSize = $true
$markNotButton.FlatStyle = 'Flat'
$markNotButton.BackColor = [System.Drawing.Color]::Firebrick
$markNotButton.ForeColor = [System.Drawing.Color]::White
$testButton = New-Object System.Windows.Forms.Button
$testButton.Text = 'Test Notification'
$testButton.AutoSize = $true
$buttons.Controls.AddRange(@($checkButton, $markButton, $markNotButton, $testButton))
$grid.Controls.Add($buttons, 0, 8)
$grid.SetColumnSpan($buttons, 2)

$refresh = {
    $selectedDate = $fields.Date.Value.Date
    $result = Invoke-SHNCheck -Config $config -Date $selectedDate
    $status = $result.Status
    if ($null -eq $status.TotalHours) {
        $fields.AzureHours.Text = 'Unable to verify'
        $fields.Remaining.Text = 'Unable to verify'
    }
    else {
        $fields.AzureHours.Text = '{0:0.####} / {1:0.####} hours' -f $status.TotalHours, $config.RequiredHours
        $fields.Remaining.Text = '{0:0.####} hours' -f $status.RemainingHours
    }
    $breakdownText = @()
    foreach ($order in $config.WorkOrders) {
        $hours = if ($result.Breakdown.ContainsKey($order.Id)) { '{0:0.####}' -f $result.Breakdown[$order.Id] } else { 'Unable to verify' }
        $breakdownText += "$($order.Id): $hours ($($order.Description))"
    }
    foreach ($key in $result.Breakdown.Keys) {
        if ($key -notin @($config.WorkOrders | ForEach-Object Id)) {
            $breakdownText += "$key`: {0:0.####} hours" -f $result.Breakdown[$key]
        }
    }
    $fields.Breakdown.Text = $breakdownText -join '; '
    if ($result.CamisState.Submitted) {
        $fields.Camis.Text = 'Camis: Submitted'
        if ($result.CamisState.ConfirmedAt) {
            $confirmedAt = [DateTimeOffset]::Parse($result.CamisState.ConfirmedAt).ToLocalTime()
            $fields.Camis.Text += "`r`nConfirmed: $($confirmedAt.ToString('dd/MM/yyyy HH:mm'))"
        }
        $fields.Camis.ForeColor = [System.Drawing.Color]::ForestGreen
    }
    else {
        $fields.Camis.Text = 'Camis: Not Submitted'
        $fields.Camis.ForeColor = [System.Drawing.Color]::DarkOrange
    }
    $fields.LastCheck.Text = ([datetime]$result.LastCheck).ToString('yyyy-MM-dd HH:mm:ss')
    $fields.Result.Text = $status.Message
    $entriesGrid.Rows.Clear()
    foreach ($entry in $result.Entries) {
        [void]$entriesGrid.Rows.Add(
            $entry.RegistrationDate,
            ('{0:0.####}' -f $entry.DurationHours),
            $entry.WorkItemId,
            $entry.Title,
            $entry.Type,
            $entry.ParentType,
            $entry.WorkOrder
        )
    }
}

$checkButton.Add_Click({ & $refresh })
$markButton.Add_Click({
    Set-SHNCamisSubmitted -Date $fields.Date.Value.Date
    & $refresh
})
$markNotButton.Add_Click({
    Set-SHNCamisNotSubmitted -Date $fields.Date.Value.Date
    & $refresh
})
$testButton.Add_Click({
    $result = Invoke-SHNCheck -Config $config -Date $fields.Date.Value.Date
    $message = Get-SHNTestNotificationMessage -Status $result.Status -RequiredHours ([double]$config.RequiredHours)
    Send-SHNNotification -Title 'Submitting Hours Notifier' -Message $message
})
$form.Add_Shown({ & $refresh })
[void]$form.ShowDialog()

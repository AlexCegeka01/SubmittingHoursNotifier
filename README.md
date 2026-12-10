# Submitting Hours Notifier

A local PowerShell 7 Windows app for Alexandru Ioan Anghel. It totals 7pace worklogs for a selected local date, authenticated user, and Azure DevOps project, then reminds about 8 hours and Camis. The two work orders are mapped to 7pace `Budget.BudgetName`:

- `QPRK400.100` — user stories and related tasks
- `QPRK403.100` — incidents and change requests

## Install and run

1. Open PowerShell 7 in this directory.
2. Run `.\Install.ps1`. This creates `config.json` from the mock-mode template if needed and registers the Monday–Friday Scheduled Task.
3. Run `pwsh -NoProfile -File .\SubmittingHoursNotifier.ps1` to open the interface.
4. Run automated tests with `pwsh -NoProfile -File .\tests\Run-Tests.ps1`.

The interface includes a date selector, 7pace total and work-order breakdown, entry details, **Check Now**, a green **Mark as submitted in Camis** button, a red **Mark as NOT submitted in Camis** button, and a dynamic **Test Notification**. The Camis label explicitly says **manual confirmation**. The scheduled job runs only while you are signed in, so Windows can display the notification. Edit `ScheduleTime` (`HH:mm`) in `config.json`, then run `.\Register-Task.ps1` to update the schedule.

## 7pace API integration

The official reference documents a stable OData v3.2 historical worklog endpoint:

`GET /api/odata/v3.2/workLogsWorkItems`

The app filters using `prefilter=Me`, a date-bounded `worklogsFilter` on `Timestamp`, and a `workItemsFilter` on `System_TeamProject`. It requests the documented `$expand=Parent` and follows OData `@odata.nextLink` pages. It also checks the returned user, project, date, and duration locally. Worklog durations (`PeriodLength`) are seconds and are divided by 3,600 for hours. Details come from the joined `WorkItem.System_Id`, `System_Title`, `System_WorkItemType`, and `System_TeamProject`, plus the parent work item's type.

Work-order classification first uses the configured parent-type mapping in `WorkOrderMapping.ParentTypeToWorkOrder`: `User Story` → `QPRK400.100`; `Incident`, `Change Request`, or `CR` → `QPRK403.100`. If the parent type is not mapped, the app falls back to a matching `Budget.BudgetName`. Entries with neither available stay in the daily total and are shown as **Not available / unmapped**. For example, the live entry on work item 105581 has a `User Story` parent, so it maps to `QPRK400.100` even though its 7pace budget fields are empty.

Sources:

- [7pace API Reference](https://timehub.7pace.com/api_reference/index.html)
- [7pace v3.2 OpenAPI specification](https://timehub.7pace.com/Content/api-reference/api-reference-v3.2.json)
- [7pace API authorization](https://support.7pace.com/hc/en-us/articles/360050677831-API-Important-Information)
- [7pace Reporting API guide](https://support.7pace.com/hc/en-us/articles/360035502332)

For Azure DevOps Services cloud, 7pace documents Bearer authentication using a 7pace Reporting API token or OAuth 2.0. This app supports a 7pace API token stored as a Windows Credential Manager **Generic Credential**. Generate the token in 7pace Timetracker **Settings → Reporting & API**. The documented token lasts one year and must be renewed in the 7pace UI. Use the user-scoped `prefilter=Me` query; do not use `/api/rest/workLogs/all`, which the docs reserve for elevated 7pace roles. Reporting API access/service-account settings may need to be enabled by your 7pace administrator.

The documented cloud host pattern is `https://{your-organization}.timehub.7pace.com`; the configuration uses `https://cgk-qpark.timehub.7pace.com` as the organization-derived default. Verify this against the exact Reporting API URL shown in your 7pace **Settings → Reporting & API**. If it differs, set `SevenPace.BaseUrl` in `config.json` to the HTTPS host only (no `/api/...` path).

### Enable live access

1. In Windows, open **Credential Manager → Windows Credentials → Add a generic credential**.
2. Set **Internet or network address** to `SubmittingHoursNotifier-7pace`; put a label in **User name** and the 7pace Reporting API token in **Password**. The token is not entered in the terminal or configuration.
3. Verify `SevenPace.BaseUrl` in `config.json`, then change `DataSource` from `Mock` to `SevenPace`.
4. Run `pwsh -NoProfile -File .\Test-7paceConnection.ps1`. It retrieves the selected date and prints sanitized entry fields without the token, user ID, or email. To save that sanitized output, pass `-SaveSanitizedPath .\7pace-sample.json`.
5. Launch or restart the app and use **Check Now**.

`config.template.json` intentionally starts in `Mock` mode. The installed `config.json` is configured for 7pace integration; until a token is available, the app reports **Unable to verify** rather than showing zero hours. Do not commit credentials or sanitized live reports containing work-item data.

`tests\fixtures\7pace-worklogs-sample.json` is a synthetic sanitized response built from the documented response schema for automated tests; it is not a response fetched from your tenant.

## Statuses, reminders, and Camis

- No entries: asks you to register 8 hours and submit in Camis.
- Below 8 hours: shows registered and missing time and reminds about Camis.
- Exactly 8 hours: congratulates on 7pace completion and asks for Camis confirmation if pending.
- Above 8 hours: asks you to verify the entries before Camis submission.
- At target with Camis confirmed: congratulates you.
- Unreachable API, invalid authentication, or an unexpected response schema: shows **Unable to verify**; it never reports the failure as zero.

Both Camis buttons update a per-date manual status under `%LOCALAPPDATA%\SubmittingHoursNotifier\state.json`. A submission confirmation stores its local date/time; marking it **Not Submitted** clears that timestamp and re-enables Camis reminders. The app never infers Camis submission from 7pace hours or claims that Camis was automatically verified. Outlook and Teams remain optional and disabled until you provide approved integration endpoints.

Scheduled notifications are deduplicated by selected date and status; a changed status on the same date can send a new notification. Weekends do not trigger scheduled reminders.

## Tests and manual checks

Run `pwsh -NoProfile -File .\tests\Run-Tests.ps1` for the mock API tests. They cover empty, single and multiple worklogs; totals below, at, and above 8; user/date filtering; missing work-order data; authentication/API/schema failures; Camis persistence; and duplicate notifications.

See [MANUAL_TEST_CHECKLIST.md](MANUAL_TEST_CHECKLIST.md) for GUI, live credential, notification, and scheduler checks.

## Uninstall

Run `.\Uninstall.ps1` to remove the scheduled task while preserving project files and configuration. Run `.\Uninstall.ps1 -RemoveLocalState` to also remove local Camis and notification state. Remove the Windows Credential Manager entry separately if you no longer want the token stored. Remove the project directory yourself if no longer needed.

## Still required for live tenant verification

Confirm the Reporting API URL displayed in your 7pace settings, generate/store a 7pace API token using the steps above, and ensure Reporting API access is enabled. No credentials were supplied or used during development; live authentication against the Q-Park tenant has not been performed.

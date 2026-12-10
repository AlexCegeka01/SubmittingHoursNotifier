# Manual test checklist

- [ ] Run `pwsh -NoProfile -File .\Install.ps1`; confirm the weekday task is registered for the configured time.
- [ ] Launch `pwsh -NoProfile -File .\SubmittingHoursNotifier.ps1`; confirm the window shows date, total, remaining hours, both work orders, Camis status, and last check.
- [ ] In mock mode, set both work-order hours to `0`; check for missing-hours reminder covering Azure/7pace and Camis.
- [ ] Set the work orders to values below 8 whose sum is below 8; confirm their sum and remaining hours are shown.
- [ ] Set the sum to exactly 8 with Camis not confirmed; confirm only Camis is requested.
- [ ] Click **Mark as submitted in Camis** at exactly 8; confirm a green manual status, local confirmation timestamp, and congratulatory status.
- [ ] Click **Mark as NOT submitted in Camis**; confirm the status turns amber, the previous timestamp is cleared, and a Camis reminder can be sent again.
- [ ] Select another date and confirm that each date retains its own Camis manual status.
- [ ] Set the sum above 8; confirm the entry-verification warning.
- [ ] Set the system date to a weekend only in a test environment or call the automated weekend test; confirm no scheduled reminder is sent.
- [ ] In `SevenPace` mode, temporarily use an invalid API host; confirm hours and remaining display **Unable to verify**, not zero.
- [ ] Store a 7pace token in Windows Credential Manager under the configured target, run `Test-7paceConnection.ps1`, and confirm the sanitized rows include date, duration, work item, type, project, and work order without token or user ID/email.
- [ ] Run `pwsh -NoProfile -File .\SubmittingHoursNotifier.ps1 -Mode Check` twice on the same weekday; confirm only one scheduled notification is shown.
- [ ] Click **Test Notification**; confirm a Windows notification appears.
- [ ] Check the task in Task Scheduler under **Task Scheduler Library** and confirm it is configured for Monday through Friday.

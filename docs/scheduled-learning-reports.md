# Scheduled private learning reports (JOH-29)

Premium learners and approved Premium tutors can opt into one weekly or monthly report schedule per authorised subject plan. Feature trials use the same effective membership rules. Pro retains on-demand monthly PDFs; Free retains the existing on-screen evidence. There is no extra report recipient, guardian invitation, email integration or new charge in this change.

## User flow

Open My Learning / Learning progress, choose a subject plan and open Report. Scheduled private reports lets the requester select weekly/monthly, a weekday or monthly date 1–28, a minute-resolution wall time, and an IANA timezone. Confirm the opt-in and save through the universal confirmation dialog. Dates and times are interpreted on the server; browser timezone conversion never changes the saved wall time. PostgreSQL uses the timezone's standard-time interpretation for repeated/skipped DST times. The UI explains this.

Reports appears in both learning workspaces. It lists dated reports in pages of ten and provides schedule pause/resume/retry controls. A notification opens the exact `learningView=reports&report=<uuid>` context after sign-in. The PDF download requires current membership, verified email, learner readiness and current explicit sharing/guardian permission. On-demand reports remain separate. Turning notifications off or revoking access pauses automation; upgrading/restoring permission does not silently resume an opted-out/paused schedule.

## Data and delivery

The migration `20261211130304_scheduled_learning_reports.sql` adds two RLS-enabled private tables with no browser or service-role table grants. Report schedules are owner/plan unique. Generated runs are unique per schedule/delivery instant. Runs persist the bounded JOH-28 canonical JSON snapshot for 90 days, with its original scope, agreed criteria, provenance, original marks, generation/data-as-of, requested recipient and reporting period. Subsequent corrections do not rewrite a delivered snapshot. Source academic records are never deleted by report retention. Schedule/run rows cascade with profile/plan deletion.

Supabase Cron runs `private.process_learning_reports(10)` every five minutes with a 45-second statement timeout. No Render background process or paid external scheduler is required. A narrow service-role-only RPC is also provided for a trusted external scheduler; it accepts only a bounded batch size, never a recipient/owner or fake clock. The connected project already has pg_cron. Other deployments must enable pg_cron before applying the migration or install an authenticated service-role job; do not advertise automation as running until its job is verified.

The worker uses row locking with SKIP LOCKED and a unique run claim. Weekly reports cover the seven complete date labels before the selected delivery date. Monthly reports cover the previous complete calendar month. On delayed recovery it coalesces missed slots into the latest due period instead of sending a backlog. Existing failed attempts keep the same reporting period when retried. New/edited/resumed schedules start at the next future slot, without generating historical backfill.

The private worker establishes only the persisted schedule owner's user context while calling the existing guarded canonical snapshot builder, checks access again, and restores its original claims on every handled outcome. No client-callable operation accepts a substitute owner. Notification insertion clears the temporary owner context so the existing self-action filter does not suppress a service-generated report. Calendar notification preferences are respected. No names, marks or detailed child records appear in notification content.

Snapshot creation and in-app delivery commit atomically. If notification insertion fails, neither a ready snapshot nor its notification survives. Access/verification/preference failures pause the schedule, while other failures retry at least ten minutes apart, at most three attempts. After that the owner can explicitly retry after a one-minute cooldown, or choose a smaller weekly/on-demand report if too large. Failures are visible in history without repeated notification alerts. Supabase's Cron job history records worker errors; report histories expose safe failure codes rather than internal SQL errors or private data.

PDF bytes are rendered on download from the exact stored snapshot using the bounded JOH-28 worker renderer. The server checks current access both before and after rendering. It compares the current plan version across rendering, independently of the historical version embedded in the snapshot. Responses remain private/no-store attachments, and client blobs are transient. No public storage URL, bearer-link bypass, email attachment or external renderer is used. Stopping delivery does not revoke copies already downloaded; the report explains that limitation.

## API

- `GET /workspace/learning/report-schedules?plan=<optional uuid>&page=1&report=<optional uuid>`: own schedule metadata and ten run summaries; no snapshot bodies are cached in the UI.
- `POST /workspace/learning/report-schedules`: `{planId, action: save|pause|resume|retry, version, data}`. Save data is exactly `{frequency, weekday, monthday, time, timeZone}`. Saves use unique owner/plan and version checks; an identical initial save can safely recover a lost response. Ownership is enforced even for pause after membership/approval loss.
- `POST /workspace/learning/reports/:report/download`: no caller-supplied period, recipient or report content; returns the current caller's saved PDF after fresh checks.

Mutations reconcile only owner-scoped report metadata. Report scheduling and downloading do not invalidate academic background data. Shared forms, invalid-field styling, Alert feedback, task-level busy indicators and dashboard-only themes are preserved.

## Verification

`node --test tests/scheduled-reports-postgres.test.mjs tests/report-schedule-api.test.mjs tests/learning-reports-pdf.test.mjs` covers Premium/wrong-owner/unverified/Free denial, SAST and DST recurrence, delayed/duplicate work, immutable snapshots, current tutor sharing, downgrade and exact trial expiry, preference pause, rollback/retry/cooldown, worker/table ACLs and retention. Full suites and production build also run.

The workspace browser runner `tasks/scheduled-reports-browser.mjs` uses isolated Chrome, real React/Express/native PostgreSQL and the production PDF renderer. It checks validated opt-in, shared confirmation, no academic reload on save, two concurrent workers delivering once, exact private link/PDF, responsive dark history, revoked tutor delivery denial and Free pause access.

Applied to the connected sandbox as `20261211132330_scheduled_learning_reports` (MCP timestamps differ from the local CLI filename; reconcile by name). Verified the Cron job is active at `*/5 * * * *`, anonymous report reads and authenticated worker execution are denied, and the service worker RPC is granted. `tests/fixtures/scheduled-reports-hosted-smoke.sql` passed hosted snapshot generation, private delivery, duplicate prevention, ordinary-user worker denial, downgrade delivery denial and queued pause. All its fixture identities, notifications and report records rolled back. Security advisor WARN counts remain unchanged (6 anonymous definer, 67 authenticated definer, 1 leaked-password setting). The two additional INFO notices are intentional RLS-enabled private tables with no direct grants or policies. No application code was deployed by applying this migration.

# JOH-23: Premium exam and topic planner

Students open **My learning → Exam planner** (`/student/dashboard?tab=progress&learningView=exams`). A private event belongs to one existing subject plan or tertiary module. The two-step form collects an upcoming exam/review, preparation start, daily study budget, topics linked to active goals and optional in-app reminders. It suggests practice dates, then lets the learner edit and review them before saving. Existing saved curriculum/module context is displayed; no separate generic curriculum assumptions are introduced.

## Scheduling and practice

Dates are SQL `date`, optional exam time is SQL `time`, and reminder instants use the IANA zone `Africa/Johannesburg`. Browser inputs retain date-only strings; SQL performs calendar arithmetic. An event without a start time remains an all-day date and closes at local 23:59:59. Study windows start today or later, last at most 365 days, and end at the event; events can be at most 730 days away. Practice estimates are 15–180 minutes, daily budgets 15–240 minutes, with 1–20 topics per event. There is an abuse guard of 100 current events and 30 new event saves/minute, independent of membership catalogue prices.

Suggestions choose less-loaded days using actual open checklist tasks, confirmed lesson durations and topics already placed in the draft. Ordinary checklist items default to a 30-minute estimate. Date-range queries use the existing learner booking index; day loads are computed once per preview. These are daily totals, not time-slot reservations or checks of tutor availability. Work above the learner's chosen budget requires an explicit workload acknowledgement. Preview is inert; saving revalidates the dates, ownership, goals and workload inside the write transaction.

Saving creates or reconciles linked JOH-22 checklist tasks. It never creates bookings, lessons, marks, skill assessments, achievements or academic evidence. Open topics can be edited, but completed/archived practice cannot be rewritten. Saved topics remain in history; unwanted practice is archived through the checklist. Archive stops the event's reminders and archives its unfinished practice. Restore preserves practice states, so archived tasks must be explicitly restored through the checklist. Past events remain readable and cannot be rescheduled; create a new upcoming review instead. No preparation completion predicts an examination result.

## Access, privacy and reliability

Every write/preview checks the learner's own `learning.examPlanner` entitlement, verified profile and current learning/guardian permission. Premium or an eligible Premium software trial is required. Tutors and their packages cannot authorise private learner schedules. Direct RPC requests, edits, archive and restore receive the same checks as the UI. Free/Pro downgrade and trial expiry preserve readable plans subject to continuing learning authorisation, while writes and reminder automation stop. Ordinary Pro checklist completion remains practice; restoring linked exam tasks requires Premium.

Private tables have RLS and no browser grants. Public user RPCs are security-invoker wrappers around owner-checking private functions. Profile/quota locks, expected event versions and request UUID/intent records prevent conflicting or duplicated saves. Interrupted final-save responses expose an exact retry that bypasses another workload preview of potentially committed tasks. Local receipts patch only owned event/checklist cache records; academic backgrounds and open modal content are preserved. Shared validation, confirmations, dashboard themes, content-shaped skeletons and keyboard-friendly controls remain in use. No additional dependencies or environment variables are required.

## Controlled reminders

Reminders default off and require explicit opt-in for each event. The existing booking/calendar notification preference also applies. A private Cron job, `aerogen-exam-reminders`, runs every five minutes with a batch of 100 owners (worker input range 1–500). It checks recipient identity, role, current entitlement, profile, learning/guardian permission, active subject plan, active goals and unfinished practice again immediately before delivery. Maintenance pauses the worker. Ineligible owners are excluded before the batch limit so they cannot starve eligible work.

The reminder normally becomes due at 09:00 SAST, 0/1/3/7 days before the event. For an early event it is capped at one hour before the start. Same-day due reminders can run at the next Cron tick; windows older than 24 hours, past events, archived events and plans without actionable practice are skipped. Restoring access does not replay an unlimited backlog. There is at most one in-app digest per learner per local day. No email or external messaging service is used. A single-event digest links directly to the private event; a multi-event digest opens the planner list.

`private.exam_reminder_days` atomically claims the unique owner/day **before** inserting a notification with `ON CONFLICT DO NOTHING`. An additional check after acquiring the owner lock handles overlapping candidate snapshots. A suppressed notification releases the provisional claim; successful delivery stores its notification reference in the same transaction. Deleting a notification does not reset the daily cap. Repeated/concurrent jobs cannot produce duplicates. The optional public worker entry point is restricted to `service_role` and verifies that JWT role, without granting broad private-schema access. User roles cannot execute it. Cron invokes the private worker directly.

## API

- GET `/workspace/learning/exams?status=active&page=1`: own preserved events, valid plan/goal options, current access decision and local date. Status: active/archived/all; ten events per page; page range 1–10000.
- GET `/workspace/learning/exams/:exam`: exact owner-authorised event, including archived records.
- POST `/workspace/learning/exams/preview`: `{examId,data,suggest}`; validates and returns normalized proposed topics, dates, workload and warnings without saving.
- POST `/workspace/learning/exams`: `{action,examId,version,requestId,data}`; create/edit/archive/restore. Create/edit require the reviewed schedule and any workload acknowledgement. Status changes use empty data. Unknown fields, invalid dates, stale versions and caller-supplied owners are rejected.
- `public.process_exam_reminders(batch)`: service-only operational fallback, returning notification/exam counts and maintenance pause state. Use Cron job run history to monitor failures.

## Deployment and verification

Applied to project `kthvlatelonjdlhsagcu` on 5 December 2026:

1. `20261205071247_premium_exam_planner.sql` — data, schedule/checklist integration, access and Cron.
2. `20261205073725_atomic_exam_reminder_claims.sql` — atomic daily delivery and narrow service worker entry point.

Deploy frontend and backend together. The guardian operator-release gate is unchanged. No new package prices or real charges are enabled. For rollback, retain the private records and stop the `aerogen-exam-reminders` Cron job before reverting the UI/API; do not drop preserved learning data.

Verification covers school and private tertiary module context, date/time boundaries, old/invalid dates, conflicts with ordinary tasks and confirmed lessons, explicit workload review, exact retry after a committed response is lost, unchanged academic data, context/owner denial, tier/trial expiry, preservation/restoration, paging, preferences, revoked permission and maintenance. Isolated Chrome/native Postgres tests include mobile dark mode, edit reconciliation and simultaneous saves. The native regression helper `tests/helpers/examReminderConcurrency.mjs` runs twelve rounds of six overlapping workers against a disposable seeded test pool and asserts one digest/claim per round. Lightweight SQL tests cannot reproduce overlapping database snapshots, so that native check supplements them.

Hosted rollback smoke (`supabase/tests/premium_exam_planner.sql`) and the actual service-role worker call passed; all fixture identities, event/request rows, notification claims and notifications rolled back. Cron is active. Advisor warning counts are unchanged; the three informational RLS-without-policy entries are expected for private RPC-only tables. Final local validation: 292 backend tests, 210 frontend tests, changed-source lint and production build passed. Browser artifacts are under workspace `tasks/exam-planner-artifacts/`; the preview fixture is frontend `tests/browser/exam-planner-preview.html`.

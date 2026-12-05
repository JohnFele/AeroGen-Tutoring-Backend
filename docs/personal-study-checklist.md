# JOH-22: personal study checklist

Learners open **My learning → Study checklist** (`/student/dashboard?tab=progress&learningView=checklist`). Pro/Premium and eligible Premium software-trial learners can create dated next actions across existing active subject plans and goals. School subjects and tertiary modules use the same saved plan/goal links. Tutors do not see or edit this private checklist, and their membership cannot grant access to a learner. Free tutor-assigned and personal core practice inside subject plans is unchanged.

Each task has a title, next action, due date, linked plan/goal, version and state (open, completed or archived). Completed tasks can be reopened; archived tasks can be restored to their former state. Archive preserves completed timestamps and history. Archived/completed plans and inactive/achieved goals preserve task history but block continuation until eligible restoration. An obsolete task can still be archived with paid access. Deleting a user or erasing their underlying plan/goal cascades to its checklist data.

## Practice versus achievement

These records live in separate private tables. Completion does not write to learning entries, goals, assessments, skill observations, lessons or payments. The UI describes checklist completion as self-recorded practice; it cannot award a mark, independently verified skill or academic achievement. There are no automatic lessons, reminders or inferred study records in JOH-22; the exam planner/reminders remain gated for JOH-23.

## API and controls

- GET `/workspace/learning/checklist?status=open&page=1`: own tasks, options, access decision, counts and pagination. Status is open/completed/archived/all, page size 20, page range 1–10000; ordering is due date then immutable ID.
- POST `/workspace/learning/checklist`: `{action,itemId,version,requestId,data}`. Actions: create/edit/complete/reopen/archive/restore. Create has null item/version; edits and transitions require the current version. Create/edit data contains planId, goalId, title (3–160 chars), nextAction (10–1000 chars) and dueDate. Other transitions accept empty data only. Unknown fields and caller-supplied owners are rejected.
- Dates are date-only in Africa/Johannesburg: new/rescheduled dates must be from today to five years ahead. An edit can retain its existing overdue date. Overdue tasks can be completed without inventing historical completion timestamps.
- Authentication, verified profile, current learning/guardian readiness and the learner's own feature entitlement are checked in SQL on every write, including restore and retries after trial/subscription expiry. Free/downgraded learners retain readable checklist history subject to continuing learning authorisation, with no writes. Existing quotas still control plan/goal restoration.
- Private security-definer functions derive `auth.uid()`, validate ownership, and use the established profile/quota locks. Public RPC wrappers use security invoker. Direct browser table access and anonymous RPC execution are revoked; RLS is enabled as defence in depth. The scoped feature-policy wrapper activates only `learning.checklist`.
- Request UUID + complete intent ensures safe retry after an interrupted response. Identical requests return the current saved task/counts, changed intent or stale versions return 409. Guardrails allow 60 new changes/minute and at most 500 open tasks; these are abuse controls, not catalogue plan benefits.

## UI and caching

Shared forms supply required stars, native constraints and invalid-field messages. Shared confirmations precede editing, archive and restore. Completion/undo are trust calls: the exact task and counts update immediately, then reconcile or roll back on failure. A failed task save offers Retry. Task receipts patch only the owner's checklist cache, preserving academic pages and modal backgrounds. Pagination fetches checklist pages; trial leases and revalidation prevent continued writes after expiry. Mobile layout, dark theme, native labelled checkboxes, focus restoration and content-shaped skeletons follow dashboard patterns. No dependency or environment-variable additions.

## Verification and deployment

Migration `20261205064827_personal_study_checklist.sql` was applied to `kthvlatelonjdlhsagcu` on 5 December 2026. Deploy the backend routes and frontend together. The existing guardian operator-release gate remains unchanged. Rollback can revert the UI/API while retaining private records; disabling paid access preserves saved history. Do not drop tables to roll back a release.

SQL/API tests: `tests/study-checklist-postgres.test.mjs`, `tests/study-checklist-api.test.mjs`; UI/cache checks: frontend `tests/study-checklist.test.mjs`. Hosted rollback smoke: `supabase/tests/personal_study_checklist.sql`. Tests cover ownership, direct requests, retries, conflicts, expiry, downgrade, restoration, pagination and unchanged academic records. The real browser/native Postgres exercise verifies cross-plan editing, shared validation/confirmations, committed-response loss without duplicates, optimistic failure rollback, concurrent version conflicts and 390px dark layout, with no save-triggered document reload or unrelated learning refetch. Hosted smoke left zero fixture accounts, task rows or request rows.

Validation: 281 backend and 206 frontend tests passed, changed-source lint and production build passed. Supabase advisors add two expected informational RLS/no-policy notices for RPC-only private tables; existing warning counts are unchanged.

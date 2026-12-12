# Operational monitoring and staged release (JOH-42 / JOH-43)

## Operator interface

Company actions → Platform settings now includes Monitoring and Release controls. Both are restricted by the existing administrator/MFA middleware and database checks. Only a verified superuser can change release stages. Guardian procedure remains its own explicit operator acceptance flow; these switches neither enable guardian requests nor grant learner permission. Existing availability is preserved on migration installation.

Monitoring reads current report backlog/retries, Featured expiry backlog, financial-environment-specific pending/failed payment events, trial/contract expiry and Cron history. Inactive jobs, missing successful runs or no success within 30 minutes are flagged. Missing Cron history is explicitly unavailable, not reported as healthy. A failure timestamp is shown separately from the latest success. Report failures handled within a successful worker invocation remain visible through report run states. Time-window indexes support new evidence/cohort/pending aggregates; existing quota, owner-plan and discovery indexes are reused rather than duplicated.

API telemetry retains fixed event/route/status labels, counts and duration aggregates per process. Slow requests and failures emit structured hosting logs; process counters reset on restart. Retain/alert on those logs through the hosting service for durable monitoring. No request body, URL/query, account ID, raw error, child attribute, identity number or assessment text is an accepted label. Browser reconciliation reports only one recognised reason, at most once per 30 seconds, and is best-effort with no background invalidation. Support/upload error logging also avoids raw provider or storage error bodies. This is not a full external tracing/alerting service.

Product metric definitions are returned alongside their counts. Evidence participation is distinct non-demo learners with assessment/work/practice entries recorded in 30 days divided by non-demo learners with a plan. It is not a claim of verified academic improvement. Trial conversion uses a matured cohort starting 30–60 days ago and successful positive subscription payments within the first 30 days in this database's financial environment. A sandbox conversion is not real revenue. Empty denominators show no cohort, not a fabricated percentage.

## Restrictive release switches and rollback

Two audited switches exist: `advanced_tools` (optional Pro/Premium capabilities) and `report_automation` (scheduled learning/tutor reports). Their stages are `public`, `pilot` and `paused`. Public still requires the normal package, role, readiness and consent. Pilot additionally requires the entitlement owner's existing student/tutor account UUID in the configured cohort. Paused denies the affected optional feature. A tutor's cohort membership does not override a learner-owned feature check.

Database entitlement decisions enforce the switch for direct RPCs as well as API calls. Release revision participates in the owner entitlement version, so existing refresh/expiry reconciliation removes protected cached access without a document reload. Cache checks remain owner/version/time scoped. Basic learning, income statements, receipts, support and single bookings remain available under their existing safeguards. Previously accepted bookings, source records, funds, subscriptions and consent are never rewritten by release rollback.

To roll back:

1. Sign in as a verified superuser, open Release controls and review the affected feature/revision.
2. Select Paused or the previously reviewed Pilot cohort, enter an operational reason without personal information and confirm. Concurrent edits require a reload instead of overwriting a newer decision.
3. Verify denied optional access through a student/tutor account and direct API/RPC. Confirm ordinary records, support, existing bookings and funds remain intact. Visible clients reconcile on their existing refresh cycle; server checks apply immediately to new protected requests. Downloaded files cannot be recalled.
4. Preserve worker/report history for diagnosis. Restoring a stage does not silently resume schedules previously paused by lost consent/access or opt-out; users explicitly resume those schedules.
5. Restore Public only after the owner reviews the defect fix and evidence. Every stage transition is audited with previous/current state, staff actor, version, time and reason. No migration rollback or deletion of academic/financial data is required.

Real payments/payouts remain disabled in live mode until an actual verified provider is implemented. A browser boolean, trial, pilot stage or superuser release decision cannot bypass that boundary. Live deployment remains a separate owner action, not an effect of creating a checklist or changing Linear status.

## Human pilot protocol and evidence

Release controls includes Human usability pilot evidence. Records are private, append-only via guarded functions, and never seeded by the application. Use anonymous codes (`P-AB12`), build references and existing issue references; do not collect names, child attributes, marks, identity documents or free-text participant testimony here. The form records scenario, role, Free/Premium package, mobile/desktop device, light/dark dashboard theme, task outcome and whether all four teach-back concepts were understood. A pass cannot be recorded without accurate teach-back. The list shows the latest 50; historic rows remain in the database for operator review.

Recruit actual consenting students and tutors; use adult participants initially while the guardian procedure is disabled. Agree participation and handle any recording outside this tool under the applicable privacy procedure. Do not substitute AI-generated personas or automated browser results for people. Cover Free/Premium learner/tutor pairs on mobile and desktop and both dashboard themes:

| Scenario | Observable task and teach-back |
| --- | --- |
| trial | Start software-only trial; explain that tuition is separately funded and no lessons are awarded. |
| learning | Create/review a genuine narrow goal and evidence; explain target versus measured improvement and self-recorded versus verified results. |
| sharing | Start a personal plan and link an approved tutor with explicit learner scope; withdraw access and confirm isolation. |
| quota_downgrade | Reach capacity, keep/archive appropriate work, review downgrade and demonstrate basic history remains accessible. |
| featured | Find the Featured explanation and distinguish it from New and Top rated; explain editorial review/expiry and no guarantee of results. |
| accessibility | Complete a task by keyboard/touch, inspect visible focus/errors, theme contrast and content-matching responsive skeletons; confirm failed saves preserve context. |

Ask participants to explain all four concepts in their own words. Record `needs_help` or `blocked` honestly, link the issue, resolve blocking accessibility/validation defects and observe a new attempt on the corrected build. Human results and the guardian operator's actual procedure acceptance/activation are release evidence still to be supplied; this implementation does not manufacture them. Prior owner approval of JOH-41 remains accepted and is not reopened.

## Verification commands

```powershell
# Backend directory: full offline backend + frontend verification and source fingerprints
npm run verify:release

# Workspace directory: disposable native PostgreSQL / real React browser checks
node --import ./Backend/AeroGen-Tutoring-Backend/tests/helpers/offline-verification.mjs tasks/joh42-performance.mjs
node --import ./Backend/AeroGen-Tutoring-Backend/tests/helpers/offline-verification.mjs tasks/joh42-43-browser.mjs
```

`tasks/joh42-performance-results.json` captures EXPLAIN ANALYZE plans/timings on 20,000 disposable records, including before/after aggregate indexing. These are selective lookup baselines, not a production load or latency guarantee. The browser harness uses real controllers and native SQL, with fixture auth; external requests are blocked. Existing production-environment negative-payment, shared/private-plan, trial, Featured and tutorial suites remain part of the full release run. Automated rehearsals do not prove that human users understand the interface.

## Delivery evidence

Final offline verification: **491 backend / 247 frontend tests passing**, stable source fingerprints, frontend build and focused lint passing. The native browser rehearsal passed at 1440px/light and 390px/dark with required/UUID validation, confirmation and paused-to-public rollback: one initial document request and one monitoring read per view, with no save-triggered reload. Screenshots and raw results are under `tasks/joh42-43-browser`; compact combined evidence is `docs/verification/joh-42-43-results.json`.

Hosted migrations applied as `20261212215338_privacy_safe_operations` and `20261212215357_staged_release_controls` (local CLI-generated filenames have earlier creation timestamps). Hosted aggregate SQL was verified directly; missing staff MFA rejected the protected RPC as expected rather than being bypassed. Anonymous execution and direct authenticated table writes are denied. Existing public-definer advisory counts remain unchanged; three new private tables intentionally have deny-all RLS with access solely through guarded functions. No hosted pilot, stage change, consent acceptance or financial event was inserted by verification.

The owner explicitly requested that real-user pilot completion remain pending. JOH-42's implementation is complete; JOH-43's controls, recorder, protocol and rehearsal are complete while actual participant observations and guardian procedure acceptance/activation remain outstanding. No commit, push, application deployment or real-money activation was performed.

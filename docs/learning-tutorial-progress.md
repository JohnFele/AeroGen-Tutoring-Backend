# JOH-21: persisted interactive learning tutorial

The student/tutor guide has six procedures: open a real plan, save or explicitly choose a goal, inspect Goals, inspect Work & results, save genuine evidence for the chosen goal, and save a reflection/check-in. Opening or cancelling a form, invalid input and failed saves cannot finish a procedure. Score, skill and habit goals require assessment, work and practice evidence respectively. Tutor evidence needs an active agreed shared goal; another participant's entry cannot finish the actor's procedure.

## Persistence and API

`20261204210904_learning_tutorial_progress.sql` adds `private.learning_tutorial_progress` and guarded private functions behind public security-invoker RPC wrappers. The row belongs to `auth.uid()` and records phase, status, plan/goal context, version, run and phase timestamps. Browser roles have no direct table access; anonymous RPC execution is revoked. Every plan read uses the existing authorised learning-progress function. Revoked/unavailable plan IDs are masked without erasing historical completion.

GET `/workspace/learning/tutorial` reads the signed-in owner's metadata. POST accepts only the allowed event, expected version, request UUID and optional plan/goal UUIDs. There is no caller-supplied owner or arbitrary step/status writer. A row lock serialises changes; same-request/same-intent retries are idempotent, and stale versions or reused requests with changed intent return 409. Proof events inspect existing academic data and never manufacture it. The legacy mark-seen RPC cannot skip new procedures.

Pause retains the phase and plan across devices. The client optimistically pauses with rollback on failure; real progress events reconcile with the server. If an academic save succeeds but metadata persistence fails, Retry resubmits only metadata. It does not duplicate a goal, assessment or reflection. Tutorial mutations patch only the tutorial cache, without a learning-page reload. Replay resets tutorial context, preserves first completion and leaves academic records unchanged. Prior `learning_tutorial_views` completions are grandfathered as completed guidance, not certified academic achievement.

## Access and training

The guide explains prerequisites for age/profile readiness, guardian clearance, consent, read-only plans and plan/goal capacity. Eligible existing goals can be chosen at full capacity. Tutors cannot upgrade a learner by changing their own membership. Role/trial changes preserve the saved guide and continue to use current learning permissions. Essential goal-setting practice is available on Free and returns to the exact learner/plan/section; sample training never creates learner evidence. The guardian operator-release gate is unchanged.

## Deployment and recovery

The migration was applied to Supabase project `kthvlatelonjdlhsagcu` on 4 December 2026. Deploy the backend GET/POST implementation and frontend together; no new dependencies or environment variables are required. Existing learning remains available if tutorial metadata cannot load: the UI provides a retry/help state. Do not delete academic records to reset a guide. Replay is the supported user reset. A release rollback can revert the client/server code while retaining the private metadata table; old mark-seen calls cannot falsely complete new guides.

## Verification

- Backend suite: 272 tests passed, including owner isolation, actual consent/agreement, evidence ownership, version conflicts, replay, revoked access and legacy completion.
- Frontend suite: 202 tests passed; changed-source lint and production build passed.
- Real browser/native Postgres integration: keyboard interaction, 390px viewport, second isolated browser resume, invalid/cancelled/failed saves, retry without duplicated academic records, full Free capacity, pending consent, Free tutor training and exact return context. No unexpected browser errors or document reloads after saves.
- Hosted transactional smoke: genuine learner/tutor procedures, private-goal denial, pending agreement, replay and revoked-access masking passed; all fixtures rolled back and no email was sent. Two existing legacy views were preserved and no tutorial-progress/test-user rows remained.
- Supabase advisor comparison: no additional warning categories/counts. One additional informational RLS-without-policy finding is expected for the private RPC-only table, whose direct browser privileges are revoked.

Hosted smoke SQL: `supabase/tests/learning_tutorial_progress.sql`. Local SQL/API checks: `tests/learning-tutorial-postgres.test.mjs` and `tests/learning-tutorial-api.test.mjs`. Frontend checks: `tests/learning-tutorial-v3.test.mjs`; runtime fixture: `tests/browser/learning-tutorial-preview.jsx`.

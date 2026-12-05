# Premium bulk preparation (JOH-25)

## Workflow

Approved Premium tutors open **Learning progress → Templates → Prepare for several learners** on a usable template. Eligible Premium software trials also permit this flow. Pro keeps the individual template workflow; Free keeps manual goals.

1. Select 1–20 authorised learner subject plans, with search. Twenty is an operational batch bound, not an additional package allowance.
2. Preview each learner’s saved study context, skills, suggested success criteria and own active/pending goal limits. Unavailable plans expose no private context and are excluded.
3. Open **Review & adapt** for each included learner. Review their context, choose an actual skill where needed, adapt the goal/lesson outline and explain its suitability. Native/shared validation runs before keeping the adaptation. Returning to a draft preserves its values; sending without all reviews focuses the first missing review and shows an error.
4. Confirm the batch. Each item creates a separate normal shared-goal proposal. Its learner must agree through the usual goal approval flow. No evidence, achievement, consent, practice completion, subscription change or calendar booking is generated.
5. Outcomes identify proposals sent, already sent or needing attention. Successful items stay unchanged. Retry only unsent proposals or refresh unsent learner contexts and review those adaptations again. A changed source template requires consistent reviewed versions.

Sending uses task loading and universal confirmation. Only affected owned plan/cache entries change; the library background and unrelated learning records do not reload. Forms, auto-sizing textareas, light/dark dashboard themes and mobile layouts reuse the existing components.

## Partial failure and safe retry

Each plan has a stable request UUID. The existing private tutor-template application ledger binds it to the exact template, plan versions and adapted content. An interrupted response can be retried with those same keys; successful items return `already_sent` and cannot create another goal or notification. Editing a successfully processed request with the same key is rejected.

If the response is unconfirmed, the UI preserves the exact adaptations and offers **Retry same proposals**. It disables editing/refreshing until the result is known. Closing an unconfirmed preparation requires confirmation and explicitly warns that its in-memory retry keys will be discarded. This flow does not persist learner drafts in browser storage; refreshing/closing starts a new preparation, not recovery of an old batch. Existing sent proposals remain in learner plan history.

Each proposal runs in a PL/pgSQL exception subtransaction. Its failure rolls back only that proposal, keeping other successes. Serialization/deadlock errors abort the whole request for a safe same-key retry. Authorised learner profiles are locked in sorted order before the tutor profile, matching the existing learner-first order and avoiding inverted batch locks.

All canonical learner quotas remain authoritative and are checked after earlier items in the same transaction. Two subjects belonging to one learner share that learner’s allowance. Pro/Free, expired Premium trials and withdrawn tutor approval cannot use the bulk endpoints. Sharing, guardian/age authorisation and versions are rechecked through the single-proposal action. Revoked access returns no private receipt; the UI removes stale context and cached plan/selection metadata.

Unexpected item errors return a safe message and stable code. Database logs contain structured `bulk_template_preview_failed` or `bulk_template_proposal_failed` events with SQLSTATE and, for a proposal, request UUID. Learner names, criteria, notes and results are not logged. Expected quota/access/version failures are shown directly as item outcomes.

## API and database

| Endpoint | Body |
| --- | --- |
| `POST /workspace/learning/templates/bulk/preview` | `templateId`, distinct `planIds` (1–20) |
| `POST /workspace/learning/templates/bulk` | `templateId`, `templateVersion`, `items` containing distinct `planId`, `planVersion`, `requestId`, adapted `data` |

Both require the signed-in approved Premium tutor. Controllers reject caller identity fields, duplicate keys, invalid UUIDs/versions and oversized lists. SQL independently validates the same boundaries (including direct RPC calls) and per-item content size. Batch input is capped at 400 KB; an adaptation at 18 KB. Public RPCs are `SECURITY INVOKER`; guarded private entry points perform privileged work. Anonymous and service-role execution, and direct browser execution of lock/validation helpers, are revoked. No new table or service key is introduced.

Applied migration: `20261205084116_premium_bulk_learning_preparation.sql` on `kthvlatelonjdlhsagcu`. It activates only `tutor.templates.bulk` readiness and composes the JOH-24 action. Guardian operator policy remains disabled/version 0 (separate JOH-43 work).

## Verification

- `node --test tests/bulk-preparation-api.test.mjs tests/bulk-preparation-postgres.test.mjs`: mixed Free/Premium learners, shared cross-subject learner quota, stale versions, explicit review, normal learner approval, revoked sharing, idempotency, downgrade and active/expired trial boundaries.
- Frontend `node --test tests/bulk-preparation.test.mjs`: mandatory individual reviews, stable retry keys, mixed versions, targeted receipt reconciliation and revoked-context cleanup.
- `tests/helpers/bulkPreparationConcurrency.mjs` requires a disposable seeded native Postgres pool. Eight overlapping reversed-order batches created exactly one new proposal per plan with no deadlocks or duplicate outcomes.
- Chrome with actual React/Express and disposable Postgres verified required selection errors, first-missing-review focus, two learner adaptations, interrupted committed partial-response retry, refreshing/reviewing only the failed learner, 390px dark layouts, downgrade hiding/denial, and zero document reloads or academic background refetches on saves. Workspace evidence: `tasks/bulk-preparation-artifacts/`.
- `tests/fixtures/bulk-preparation-hosted-smoke.sql` passed against the hosted project and rolls back all users, notices and learning records. It verifies mixed quota outcomes, retry, learner approval and Pro denial. Zero fixture users survive.
- Full suites: 307 backend / 216 frontend tests passed. Production build and changed-file lint pass. Existing large-bundle warnings and unrelated whole-project lint issues remain. Supabase advisor counts are unchanged: 72 RLS INFO, 6 anonymous-definer WARN, 71 authenticated-definer WARN and 1 leaked-password WARN.

The migration is live; application files are uncommitted and require the normal frontend/backend deployment before the new interface/endpoints appear on Netlify/Render. This task does not commit, push or deploy. JOH-26 is still Backlog and is not implemented here.

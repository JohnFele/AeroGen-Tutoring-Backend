# Reusable tutor templates (JOH-24)

## User flow

Approved tutors open **Learning progress → Templates**, or follow **Use a template** from a learner’s Goals tab. Resources & upskilling also links to the library.

1. Create a generic assessment, skill or practice goal. A lesson template adds objective, retrieval, explanation, guided practice, independent check, next practice and planned minutes. Review dates are relative, not copied from a learner.
2. Choose an active learner-approved subject plan. The adaptation shows the learner, saved study context and learner package usage. Match a skill to the actual learner plan when needed.
3. Adapt the criteria, date and preparation; explain how it suits the learner and confirm the context review. Confirm sending the proposal.
4. The usual shared-goal approval flow applies. The learner can agree or request changes. Preparation alone creates no achievement, assessment, practice completion or calendar booking.

The original adaptation and lesson outline remain visible to authorised participants under the goal’s **Adapted preparation** disclosure. Later template edits/deletion do not rewrite earlier proposals. Later goal revisions retain their own criteria and history.

## Packages and storage

Limits use the approved membership catalogue and current contract/trial snapshot: Pro 10, Premium 50. A duplicate is a new stored template and consumes a slot. All stored templates count, including excess templates after a downgrade.

Within paid access, templates beyond the limit are preserved read-only. **Make usable** exchanges which templates occupy the usable slots. Delete unwanted templates to release actual storage, or upgrade to restore additional slots. Free users retain manual goals; direct paid library, preview and mutation calls are denied. Previously saved templates remain private and become available again with eligible access. No template purchase grants the learner a higher package.

## Boundaries

- Four private RLS tables; no browser table grants. Public RPCs are invokers; only guarded private entry points are executable by authenticated users. Helpers and the previous record reader are not directly executable.
- Tutors can only read/change their own templates and adapt to currently authorised shared plans. Learner age, guardian permission, sharing expiry/revocation and canonical goal quotas still apply.
- Explicit field allowlists and canonical goal validators reject learner record IDs, result/status fields and invalid criteria. Library content has a privacy confirmation plus guards for email, URLs, long numeric identifiers, UUIDs and known authorised learners’ full names. These checks assist review; they cannot identify every possible personal name or secret in free text. The library offers no import of learner records/evidence.
- Owner locks serialize storage changes. Application locks follow the existing learner-first profile order before template/quota work. Versions prevent overwriting changed content; owner-scoped idempotency keys prevent duplicate storage/proposals after interrupted responses.
- Library pages contain ten templates. Candidate plans are scoped through the tutor’s indexed active access grants before per-plan privacy checks.
- Receipts update only the owner’s library/affected learner plan caches. Preview is inert. Other learning records and modal backgrounds do not reload. Saves/deletion/application use shared task loading and universal confirmation; forms use shared validation and auto-sizing textareas.

## APIs

All endpoints require the authenticated, approved tutor account. Database authorisation remains authoritative.

| Endpoint | Purpose |
| --- | --- |
| `GET /workspace/learning/templates?status=all&page=1` | Own library, usage, usable/excess filters and eligible plan metadata |
| `POST /workspace/learning/templates` | `create`, `edit`, `duplicate`, `prioritize`, `delete`; request ID and current version required |
| `POST /workspace/learning/templates/preview` | Review one template against one authorised plan; no writes |
| `POST /workspace/learning/templates/apply` | Adapted goal/outline, review confirmation, template/plan versions and request ID; normal learner approval |

## Delivery and verification

Applied to project `kthvlatelonjdlhsagcu`:

- `20261205075502_tutor_template_library.sql`
- `20261205082336_tutor_template_plan_scope.sql`
- `20261205082623_tutor_template_retry_receipts.sql`

Run `node --test tests/tutor-templates-api.test.mjs tests/tutor-templates-postgres.test.mjs`. Frontend: `node --test tests/tutor-templates.test.mjs`. Native Postgres concurrency helper: `tests/helpers/tutorTemplateConcurrency.mjs` requires a disposable seeded pool and refuses non-fixture identities.

Verified storage bounds, duplicate capacity/privacy, downgrade slot choices, Free/expired trial denial, generic-content guards, adaptation/normal approval, learner quotas, source edit/deletion preservation and revoked access. Eight concurrent create/duplicate workers competing for one slot produced one success and seven capacity rejections.

Validation: 300 backend and 213 frontend tests passed; focused retry-after-duplicate-deletion checks also passed after the final receipt correction. Production build and lint on all changed modules pass. Whole-project ESLint still reports 16 pre-existing errors in `src/pages/testPage.jsx` and older browser preview fixtures; those unrelated files were not changed. Existing large-bundle build warnings remain.

Chrome checks used the actual React components, Express controllers and disposable native Postgres: required-field styling, interrupted committed-save retry, goal/lesson editing and adaptation, learner approval, mobile 390px/dark theme, no document reload or academic background refetch on saves. Local artifacts: workspace `tasks/tutor-templates-artifacts/`.

`tests/fixtures/tutor-templates-hosted-smoke.sql` is explicitly rollback-only. Hosted CRUD/proposal/retry/Free denial passed, with zero surviving fixture users/templates. Public RPCs have no anonymous execution; helper grants are closed. Security advisor WARN counts remain 6 anonymous functions, 71 authenticated functions and 1 leaked-password setting (pre-existing); four additional RLS-without-policy INFO entries are expected for RPC-only private tables. Guardian operator activation remains separate under JOH-43; the policy stays disabled/version 0.

Deployment of these uncommitted application files is still required to expose the new interface/endpoints on Netlify/Render. This task does not commit, push or deploy. JOH-25 bulk preparation remains unimplemented.

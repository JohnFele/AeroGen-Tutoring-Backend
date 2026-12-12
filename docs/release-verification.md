# Membership release verification (JOH-41)

This is verification tooling, not a new subscription or a payment-provider activation. It exercises the implemented membership, consent, learning, resource, discovery and funding boundaries. The coverage manifest is `docs/release-matrix.json`; every referenced test file must exist before the runner starts.

## Repeatable default check

From `Backend/AeroGen-Tutoring-Backend`, with both repositories and their locked dependencies installed:

```powershell
npm run verify:release
```

The runner executes every backend and frontend `tests/*.test.mjs` file, including SQL tests against disposable in-memory PostgreSQL fixtures. It writes `verification-artifacts/backend.tap`, `frontend.tap` and `results.json`. The directory is ignored by Git. To choose another destination:

```powershell
node scripts/verify-release.mjs --output=../../tasks/joh41-verification
```

`--backend-only` is available for focused work and explicitly records `coverageComplete: false`; it is not full release evidence. A failed suite stops the run and returns a nonzero exit code. Missing coverage files or changes to the fingerprinted sources also prevent a successful result. Evidence records exact executable/arguments, working directories, test files, exit codes, counts and before/after SHA-256 source fingerprints. Source hashing includes application code, tests, backend scripts and migrations, package files and the coverage manifest; it excludes secrets and generated artifacts.

`tests/helpers/offline-verification.mjs` is preloaded before test imports. It rejects external fetch/HTTP/socket requests, permits loopback fixtures, and blanks worker/mail credentials so normal dotenv loading cannot restore them. `verification-isolation.test.mjs` checks those protections and a functioning loopback request. These are safeguards for trusted test code, not an OS sandbox or protection against deliberately malicious child processes. Default verification does not call the hosted database, email provider or payment provider. Notifications and payments created inside fixtures are disposable database rows, not live deliveries or real money.

## Access matrix and negative cases

`tests/release-access-matrix.test.mjs` adds 48 combinations: student/tutor, Free/Pro/Premium/active trial/expired trial/expired paid, and ready/incomplete profile/unverified email/consent or identity restriction. It uses the real database entitlement functions. Active trials lose usable access when readiness is withdrawn; reads cannot extend the stored trial or mint money. Expired paid coverage is beyond the seven-day renewal buffer; lifecycle tests separately check the buffer boundaries. Forged user metadata and substituted owner arguments do not change entitlement ownership or financial tier.

The linked existing suites cover personal/shared plans, pending and revoked guardian authority, tutor approval and identity correction, revoked tutor sharing, canonical score/skill/habit evidence, direct API/RPC/storage attacks, private report links, tier/trial expiry, failed refunds/payouts, sandbox isolation and forged browser payment success. Featured checks include Free/paid parity, eligibility, editorial review, expiry, rotation and consideration cooldown. Recurrence belongs to the initiator while existing accepted bookings are preserved. Frontend checks cover owner-scoped caches, stale responses, expiry/revocation, confirmations and rollback without reloading the background.

## Native concurrency and browser evidence

The workspace's existing developer fixture harnesses use native disposable PostgreSQL, loopback Express/Vite and headless Chrome. They require the locally installed fixture dependencies in `tasks/quota-trial-validation` and `tasks/catalogue-local-validation`, in addition to the two application repositories. These harnesses are workspace validation tools, not installed by the backend npm script or asserted to be clean-clone CI jobs.

From the workspace root:

```powershell
node tasks/joh41-isolated-flows.mjs
```

This sequential runner preloads the same offline guard in each fixture process and records commands by harness name, exit codes, durations and individual logs under `tasks/joh41-flows`. It runs:

| Harness | Boundary exercised |
| --- | --- |
| `quota-trial-validation/concurrency.mjs` | Two independent actors contend for the last learner-wide goal slot: one approval; concurrent trial starts store one trial and no billing event. |
| `joh41-tutor-concurrency.mjs` | Eight native transactions contend for one Pro template slot: one saved, seven capacity denials. |
| `guardian-browser.mjs` | Minor/guardian verification and staff authority review using fixture mail. |
| `learning-tutorial-browser.mjs` | Actual interactive tutorial, persisted resume, personal/shared plan and training hand-off; no fabricated evidence or document reload. |
| `resource-delivery-browser.mjs` | Protected library/course/download UI and mobile/desktop access boundaries. |
| `featured-consideration-browser.mjs` | Free/paid request parity, review, cooldown and stale state. |
| `recurrence-browser.mjs` | Role/tier recurrence UI using mocked transport; real SQL recurrence is checked separately by the automated suite. |
| `package-status-browser.mjs` | Expiry and owner-scoped UI/cache reconciliation. |
| `lesson-packs-browser.mjs` | Reviewed pack purchase/use/refund and two native transactions contending for a final funded unit. |

An initial run used the obsolete `personal-linking-browser.mjs` fixture, which lacked the current tutorial contract. It was replaced by the current interactive tutorial harness. That harness's resource schema was also brought up to the current protected-library migrations. Those initial fixture failures are retained in workspace logs; they were not product changes or ignored passing checks. Final evidence uses the corrected current harness.

## Optional hosted read-only check

Run `supabase/tests/release_privileges.sql` in the intended project's SQL Editor or through an authorised SQL connection. This is deliberately separate from default offline verification. It performs no writes and checks the relations/functions actually exist before asserting privileges, avoiding vacuous success. It checks both client roles against six financial/booking relations and six worker functions, plus the protected library bucket. This complements fixture attacks; it is not an exhaustive audit of every hosted object or bucket.

## Recorded result and limits

The recorded run passed **488 backend tests and 245 frontend tests**, with identical before/after source fingerprints. All **nine isolated browser/native concurrency flows** also exited successfully. Compact evidence is in `docs/verification/joh-41-results.json`; raw TAP and browser logs remain in the workspace artifact directories. The read-only hosted check passed 12 relation/role and 12 worker/role assertions with zero writes, and confirmed the library bucket is private.

The owner confirmed that the checks had already been reviewed and approved, satisfying the ticket sign-off. No additional review or PR is required for closing JOH-41 under that clarification; no new independent review or PR is claimed here. This verification is not a production launch approval. No live payment/payout gateway, hosted schema migration, deployment, commit or push was performed for JOH-41. Operational monitoring, query performance and privacy-safe product metrics are JOH-42, not claims made by this test run.

# JOH-9: owner-scoped feature access

The database is authoritative. `my_feature_entitlements()` / GET `/workspace/entitlements` return only the caller's snapshot. `check_my_feature_access(feature, plan)` / GET `/workspace/entitlements/check` resolve a learner-scoped feature from an authorised plan, never a caller-provided account ID. A tutor's preparation package cannot change learner allowances. Staff do not inherit access to academic records.

The snapshot separates immutable financial terms from effective software access, with catalogue/policy version, source, limits, active/paused usage, bounded pending usage, readiness and the next server-time expiry. Reads do not renew subscriptions, charge, mint credits or call `sync_membership`. They reconcile learning archives once when capacity changes. Expired unrenewed access falls back to Free until the billing system verifies a new paid period. Existing financial records and booking terms remain unchanged.

JOH-11 implements explicit activation through `start_my_feature_trial(request)` and POST `/workspace/trial`. Trials refer to an immutable Premium software catalogue and last exactly 720 hours, never changing the financial plan or commission. A role change selects the appropriate software plan in that same catalogue without changing the end date. Revoked, not-yet-started, expired and unready grants cannot apply. No client table grants exist. See [Learning quotas and trials](learning-membership-lifecycle.md).

Slices:
1. Resolver, feature policy, structured denials and SQL owner/tier/expiry tests.
2. Database guards for existing recurring-request writes and resource reads/answers/saves; preserve consent and learner readiness on core learning calls. Worker entry point is service-role-only and rechecks the job owner's resource access.
3. Authenticated Express endpoints, error translation, account-scoped expiring UI state and locked-feature feedback, plus integration/browser verification.

Free retains core booking, basic learning/feedback, safeguarding, receipts and tutor income records. Existing advanced functionality uses the common policy; future analysis, true period PDFs, templates, planners and scheduled delivery remain explicitly unavailable until their implementation tickets enable them. Changing marketing text does not implement a feature.

JOH-10 now enforces transactional plan/goal activation and deterministic downgrade archiving. `quotaEnforcementReady: true` accompanies `usage.activePlans`, `activeGoals`, `pendingPlans` and `pendingGoals`. Active and paused records count; achieved goals and closed plans do not. Archived data remains readable under existing consent, with restoration requiring available capacity. The prior JOH-9 stored-record counters are not active-slot usage and are superseded by this lifecycle.

Every protected operation checks server time and permissions again. Browser locks are explanatory only. Resource caches must be account scoped, discarded when their entitlement version changes, and expired at the server-provided boundary. Never put entitlements in local storage or infer them from a redirect, editable profile metadata or an optimistic payment result.

Applied to hosted project `kthvlatelonjdlhsagcu` on 2 December 2026 as `20261202105301_owner_scoped_entitlements.sql`. The local filename matches the version recorded by Supabase MCP. The read-only transaction in `supabase/tests/owner_scoped_entitlements.sql` passed against an existing eligible tutor, including the real learning reader and locked-resource payloads. Membership count/fingerprint and billing-event count matched the pre-migration baseline; no trials were activated.

The worker wrapper is service-role-only and uses a fixed, empty search path plus an explicit JWT-role check. It does not grant workers USAGE on the private schema. Future jobs must call it with their recorded actor and plan before accessing content or delivering output. Authenticated callers cannot supply a worker actor.

Validation after JOH-10/11: all 171 backend tests pass, including 45 entitlement/quota/trial SQL/API checks. The private trial and lifecycle tables deliberately have RLS enabled with no client policies or table grants. Hosted security warnings did not increase; their informational deny-by-default RLS notices are expected.

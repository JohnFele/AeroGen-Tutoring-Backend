# JOH-18: learner-controlled personal plan sharing

My Learning → My plans → open a personal plan → Share with a tutor. The learner chooses an approved tutor through a confirmed or recently completed booking for that subject, reads the scope, checks the consent field and confirms the change. Access lasts 90 days. Changing tutor revokes the previous active grant atomically. Renewing access requires fresh consent. Revoke access is available without an upgrade or a complete profile.

For a tertiary module, the learner must additionally confirm that the chosen booked lesson supports that named module. This is an explicit mapping, not automatic equivalence between a broad catalogue subject and a particular institution's course. Stored curriculum/module context remains unchanged.

Tutors can request personal-plan access from an eligible subject booking. A request lasts 14 days, grants no academic read/write/history access and returns only metadata already related to the booked subject. Recent rejected/revoked requests cannot be immediately repeated. The learner must explicitly approve the request. Archived plans must be restored before sharing. Booking eligibility, approval, learner readiness and guardian sharing scope are rechecked on the server.

## Provenance and ongoing work

The original plan stays in place, with its original education snapshot, goals, entries, baseline and history. Personal goals retain `source=self_recorded`; earlier entries retain their original source and review status. Tutors cannot edit, confirm or blanket-verify those records. Owners can continue their personal goals. Newly proposed shared goals use the existing two-party agreement and tutor review workflow. Each goal/entry's source drives its editor, chart and labels, including after revocation. Personal and shared completion summaries remain separate.

Learner-wide plan/goal capacity always comes from the learner's membership. A Premium tutor does not upgrade a Free learner, and a Premium learner does not upgrade a Free tutor. Sharing itself adds no plan, lesson credit, payment or subscription. Existing chat eligibility remains based on bookings; learning access grants do not open conversations.

## Boundaries and concurrency

- `GET /workspace/learning/plans/:plan/link-options` uses the owner-only, invoker RPC `my_personal_plan_link_options`.
- Existing learning actions accept `linkPersonalPlan` and `requestPersonalPlanAccess`; personal access approval requires explicit consent. Revoke/decline remain owner-only.
- Consent time and eligible booking are stored on the private access grant. An audit event records scope and decision; only affected counterparties are notified.
- Private helper execution and all retained legacy writers remain revoked from browser roles. Legacy sharing cannot bypass the new consent flow.
- Read/write/history authorisation checks current approved tutor and guardian scope. A denied detail read hides that cached detail rather than continuing to display it after denial. Already disclosed data cannot be withdrawn from a recipient's memory or exports.
- Tutor actor quota scope precedes learner scope. Multi-learner overview reads lock learner scopes in stable order. Plan versions reject concurrent changes; request IDs are checked against the original payload.
- Successful owner mutations patch the affected plan's cache. Other revalidation preserves loaded content and task feedback; no whole-page navigation reload is required.

## Verification — 4 December 2026

Migration `20261204154227_personal_plan_tutor_linking.sql` is applied to sandbox Supabase. No new dependencies or environment variables are required. Deploy the updated backend and frontend together to expose the new routes and screens.

All 253 backend and 198 frontend tests pass, alongside changed-file ESLint and the production build. PostgreSQL fixtures cover consent, private pending requests, source preservation, both membership combinations, mismatched subjects, explicit tertiary-module mapping, guardian scope, replay, switching, expiry, revocation and retained helper privileges.

The isolated native PostgreSQL/browser walkthrough covers request → approval → personal history → new shared goal → learner agreement → mandatory consent → tutor switch → revocation. Mobile/desktop layouts had no overflow or page errors, and mutation saves caused zero document reloads. Six rounds of simultaneous overview/detail/entitlement/write operations passed. Two simultaneous tutor switches admitted one change and rejected the stale version, retaining one active tutor.

The hosted smoke test `supabase/tests/personal_plan_tutor_linking.sql` rolls back every fixture. It verified consent, unverified historical evidence, tutor reads and post-revocation read/history denial. Existing counts remained 1 plan, 2 goals, 1 entry and 1 access record; the plan fingerprint stayed `7ffe4ea5abdc5f93e35cadc57d1bf149`. Zero fixture accounts remained. Security-advisor findings did not increase or change (ignoring observation timestamps).

[JOH-19](canonical-learning-progress.md) now unifies progress calculations across consumers, preserving personal/shared source boundaries and accepted education/goal context. The operator review gate for JOH-15 remains unchanged; this migration does not approve guardian requests or enable that public procedure.

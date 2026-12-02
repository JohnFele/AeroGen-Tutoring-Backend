# JOH-6: Subject plans, goals, permissions and capacity

Date: 21 November 2026 (Africa/Johannesburg).
Owner: John Fele.
Decision: Owner approved the explained rules, terminology and 1/5/15 plan and 3/20/60 goal limits in the conversation.
Issue: [JOH-6](https://linear.app/johns-work/issue/JOH-6/approve-learning-readiness-personal-plan-permissions-and-quota).

## Delivery boundary

JOH-6 is a decision gate, not the entitlement rollout. This document is the implementation contract for JOH-9, JOH-10, JOH-11, JOH-15, JOH-16 and JOH-18. The current app still requires an eligible lesson relationship for shared plans and does not yet enforce these membership capacities. The wording update does not grant private-plan creation, guardian access, a trial or a different subscription. Do not mark the dependent build tickets complete from this decision.

Product approval does not establish that an identity-verification provider or guardian evidence process has been implemented or legally assessed. Before the under-18 path is enabled, JOH-15 must verify that process and record the operator's acceptance of its evidence and retention handling. Existing restrictions remain until then.

## User-facing model

- **Subject plan**: one learner's workspace for a subject or university/college module and its curriculum/level/assessment context. It contains goals, activities, results, evidence and reviews. Example: Grade 12 Mathematics, Term 1. Use "Subject plans" in My Learning, overview links, forms, help and reports; internal learning-plan IDs and API names need not change.
- **Goal**: a measurable outcome within that plan, with success criteria and a deadline. Example: increase comparable algebra results from 45% to 65% by 30 March. Score, skill and practice goals remain distinct.
- A plan is a container, not another goal, a lesson booking, a purchased lesson or a subscription. Multiple goals share one plan. The goal limit is across the learner's account, not per plan or tutor.
- Activities measure practice. Reviewed comparable independent results measure assessment improvement. Confidence is separate. Do not combine these into a single academic score or claim guaranteed improvement.

## Ownership and actor matrix

| Actor/state | Personal plan | Shared plan | Verification and access |
| --- | --- | --- | --- |
| Eligible adult learner | Create, read, edit own goals and self-recorded results within capacity; no tutor/booking required | Explicitly choose the subject and eligible tutor to share; accept/reject tutor proposals | Cannot label their own evidence tutor-verified; may revoke tutor access |
| Eligible learner under 18 with valid required authorisation | Same learner workflow within the authorised scope | Learner sharing plus any required guardian scope; no automatic access to every subject | Guardian authorisation is independent of membership and tutor approval |
| Missing date of birth, pending/expired/revoked required authorisation, or suspended learning access | No new learning data or activation until resolved | No new sharing or mutations; do not expose records to an unapproved contact | Preserve existing records under restricted access and the applicable retention process; offer the corrective next step |
| Approved tutor with an eligible relationship and current scoped learner approval | No access | Read and perform core feedback, evidence review and goal proposals only in authorised plans | Tutor cannot approve the learner's side of a goal or change their subscription/capacity |
| Tutor with pending, expired or revoked access; old/replaced tutor | No access | No plan content, downloads, cached detail or scheduled delivery | A request exposes only safe request metadata until approval |
| Guardian contact without verified identity/relationship/authority | No access | No access | An email address or checkbox alone grants nothing; no parent dashboard is implied |
| Admin/superuser | No default academic browsing permission | Only audited, authorised support/safety access necessary for a case | Staff membership status is not permission to read every learner record or forge assessment evidence |

Shared goal changes preserve the last agreed version until both parties approve the same new version. Personal evidence stays labelled self-recorded; sharing with a tutor never retrospectively verifies it. An eligible existing lesson relationship permits a tutor request, not automatic academic-record access. Keep the existing 90-day tutor-sharing grant and revocation controls until a separately approved change; membership renewal must not silently renew a sharing grant.

## Readiness and guardian evidence

Use verified account identity, required saved profile fields and server-derived age from the saved date of birth. Do not ask for age on each plan. Missing or disputed age is an explicit readiness state, never an implicit adult default.

An authorisation record must identify the learner, the competent adult, their verified contact, checked relationship/authority, the purposes/data and sharing scope agreed, the policy version, the affirmative decision and timestamp, the verification method/reference and reviewer where manual review is needed. Record expiry when required by the reviewed policy and all revocation/replacement decisions. Keep sensitive evidence private with restricted reviewer access; do not collect copies of identity documents by default or put evidence in notifications or analytics. Verified contact ownership alone does not prove the adult's relationship or legal authority.

This is the app's technical minimum, not a claim that a generic checklist meets every legal circumstance. The operator must accept a fit-for-purpose verification and retention procedure before that flow is launched. Reference reviewed for this decision: [Information Regulator guidance on children's personal information](https://inforegulator.org.za/wp-content/uploads/2020/07/GuidanceNote-Processing-PersonalInformation-Children-20210628-1.pdf), particularly the distinction between consent by a competent person and other authorisation routes.

Revocation blocks affected reads, writes, exports and queued report delivery immediately, including direct RPC calls. Preserve an audit record; do not delete or email the child's academic history as a side effect. Reauthorisation is explicit and restores only its approved scope. At adulthood, request the learner's own processing/sharing decision before broader access; do not restart a consumed trial.

Student trial activation requires verified email, completed required profile and current learning authorisation. A pending guardian decision must not consume trial days or permit purchasing blocked learning benefits. An eligible tutor's trial requires verified email, complete required profile, approved tutor status and required identity clearance; no enrolled learner or purchased lesson is needed to start it. A trial is explicitly started once and remains software-only, with no tuition credits. JOH-11 implements its server clock and exact expiry.

## Capacity and state lifecycle

| Learner capacity | Free | Pro | Premium / eligible Premium trial |
| --- | ---: | ---: | ---: |
| Subject plans | 1 | 5 | 15 |
| Goals across all counting plans | 3 | 20 | 60 |

The learner's effective entitlement controls these capacities even when a tutor creates the proposal. A Premium tutor cannot give a Free learner extra slots. A Free tutor can support a Premium learner's core shared goals without buying Premium. Tutor templates, bulk work and advanced analysis are controlled separately by the tutor's package.

| State | Counts towards active capacity? | Behaviour |
| --- | --- | --- |
| Active / in progress | Yes | Normal authorised work |
| Paused | Yes | Preserves the reserved slot; pausing cannot bypass the limit |
| Pending / proposed | No; a separate bounded queue | Activation needs agreement/readiness and an atomic capacity check |
| Completed goal / confirmed achieved goal | No | Keep evidence/history readable; restoring or reopening must acquire a slot |
| Completed plan | No | Historical, read-only until explicitly reopened with capacity |
| Archived / cancelled | No | Preserve historical data; restore with a fresh permission/capacity check |

An apparently full progress bar is not confirmed achievement. Keep counting an active shared goal until the existing agreement and achievement-confirmation rules are met. A pending amendment does not create a second active goal or replace the approved one. A pending tutor-access request does not create a second subject plan or expose its data.

Bound pending plan proposals and goal proposals separately to the same numeric capacities as the corresponding active pool. They cannot execute paid features or become active by being drafted. Replacing a pending revision uses the same pending record. Reject duplicates/replays and apply rate limits. This queue rule is an implementation default using the approved limits, not an extra paid benefit.

Count goals in active or paused plans only. Archiving/completing a plan makes its goals historical without changing their evidence or original outcome status. Restoring a plan checks the plan slot and all goals being restored in one transaction; if they will not fit, require a chosen subset. Simultaneous learner/tutor actions, repeated requests, direct RPC and stale browser state must not exceed capacity. Membership capacity never overrides permissions or evidence validation.

## Downgrades and trial expiry

Owner policy update, 2 December 2026: JOH-12 will provide a seven-day (168-hour) software-access buffer after a failed paid renewal, measured from the original renewal due time. Keep existing learning limits during this buffer and defer capacity archiving until its deadline if payment is still unpaid. Retries do not extend it. This does not extend trial expiry or voluntary cancellation. The change is approved for JOH-12 implementation; current runtime behaviour is unchanged until that ticket is delivered.

At scheduling time show the effective date, future limits and affected records. Let the learner choose which existing plans and goals remain active. Keep paid access until the contractual paid-through date; on exact trial expiry or effective downgrade apply the lower limits using server time.

Validate the saved keep-list again at transition time. Keep valid explicitly selected records first; fill remaining capacity by most recent substantive server-recorded learning activity, then creation timestamp, then stable ID (descending ties). Reading a plan, page refreshes and background jobs do not refresh its priority. Within retained plans apply the same rule to counting goals. Excess records become read-only archived records with reason, prior state and transition timestamp; never delete them, evidence, paid lessons or financial history. Recompute only when state changes, not on every page visit.

Do not silently reactivate archived records after upgrading. Offer restore with current permissions and atomic capacity checks. History and core safety/support routes remain available under their existing authorisation; changing membership must not revive revoked guardian/tutor access. On an authorisation revocation, access restrictions take precedence over the normal readable-history experience.

## Scenario walkthroughs and build acceptance

1. **Adult, no lessons:** verified/completed profile -> explicit learning enablement -> personal Mathematics plan -> three Free goals. A fourth active goal is blocked before saving. Self-recorded results are visibly distinct from tutor-verified results. No fake tutor or booking is created.
2. **Minor, missing consent:** use saved birth date -> resumable authorisation request. No academic-data entry, trial clock or blocked-feature sale starts. Verified scoped authorisation permits the relevant learning flow without contacting support as the ordinary path.
3. **Consent revoked:** affected access, mutations and report jobs stop immediately; records and decision history are preserved. Neither a payment nor an existing browser modal bypasses the restriction.
4. **Free learner, Premium tutor:** any new approved goal still fits the learner's three-goal capacity. Two simultaneous acceptances for the last slot yield one success and one actionable capacity response; no partially active goal remains.
5. **Changed tutor:** revoke/expire the first grant, request and approve the new tutor for the chosen scope. The former tutor loses access; baseline context, original authorship, corrections and prior verification remain. Old self-recorded marks do not become verified automatically.
6. **Premium to Free:** choose one retained plan and three retained goals; archive the excess at the effective time. Without a choice, use the deterministic fallback above. Completing a goal frees capacity; pausing does not.
7. **Changed curriculum/grade/module:** preserve the recorded curriculum, phase/grade/year, institution/module and assessment scope on historical records. Start a new comparable series when scope changes; do not relabel prior marks using the current profile.

Decision walkthroughs above are specification checks, not claims of passing runtime tests. JOH-9/10 must prove the entitlement/transaction and direct-RPC cases; JOH-11 trial timing; JOH-15 guardian verification/revocation; JOH-16 private-plan creation; JOH-18 scoped linking. Their SQL/API/browser evidence is required before the new rules are advertised as active.

JOH-12 delivery, 2 December 2026: the approved 168-hour unpaid-renewal buffer is implemented. Capacity reconciliation preserves paid software limits through its exact deadline. Trial expiry and voluntary cancellation remain excluded. See [subscription lifecycle](../subscription-lifecycle.md).

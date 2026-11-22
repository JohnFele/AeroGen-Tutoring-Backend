# JOH-5: Membership pricing and payment launch decision

Date: 21 November 2026 (Africa/Johannesburg).
Owner: John Fele.
Status: Commercial values approved; admin change-control condition implemented and verified in Supabase. Application deployment pending.
Issue: [JOH-5](https://linear.app/johns-work/issue/JOH-5/approve-membership-pricing-commissions-and-payment-launch-scope).

## Scope and authority

This record proposes the commercial rules for subsequent implementation tickets. Approving it authorises those rules as the implementation baseline; it does not charge customers, change existing accounts, migrate funded balances, select a production provider or deploy the app. JOH-6 and JOH-7 remain separate decision gates.

The existing runtime is unchanged: students currently have Pay Per Session, Learning Package and Premium Success; tutors have Basic, Pro and Elite. The proposed names and prices below take effect only through the versioned catalogue and billing implementation tickets.

## Recommended decisions

| Account | Free / 30 days | Pro / 30 days | Premium / 30 days |
|---|---|---|---|
| Student membership | R0 | R79 | R149 |
| Tutor membership | R0 | R149 | R299 |
| Tutor commission on newly funded tuition | 15% | 12% | 10% |

Prices are proposed customer-facing ZAR amounts, not validated profitability or tax conclusions. Billing periods are exactly 30 × 24 hours; do not advertise these as calendar-month billing. Annual billing is excluded initially. Tutor commission is deducted from qualifying lesson revenue, never from a student's membership fee. Do not invent additional gateway or payout charges.

1. **Separate software and tuition.** Membership buys platform tools. Lessons are paid separately using the tutor's online/physical rate and duration. No new membership includes lesson credits, cash or free tutor time. Preserve legitimate funded legacy entitlements under their original, versioned terms; simulated balances remain simulated.
2. **Keep the trial software-only.** An eligible user explicitly starts one 30-day Premium feature trial without a card or automatic charge. Tutor trials retain the Free commission of 15%; reduced commission requires a funded paid membership. Trial readiness, consent and quotas remain subject to JOH-6.
3. **Begin with a sandbox release.** Membership purchases, renewals, tuition refunds and payouts are simulated during this release. A customer-supplied success flag cannot authorise production access or money. Clearly identify simulated transactions and receipts; do not present simulated earnings as real proof of income.
4. **Defer optional lesson packs.** JOH-39 is outside the initial release. Preserve valid existing purchased credits and history; do not create new four/eight-lesson packs until separately approved.
5. **Keep core protections available.** Free users retain booking, saved tutors, basic progress/feedback, safety support, receipts, disputes, legitimate refunds, payouts and personal income records. Feature limits are defined by the catalogue and JOH-6; membership is not permission to view another user's data.

## Billing changes and refunds

- Free-to-paid activation starts a new 30-day period after verified payment (or explicitly labelled sandbox success). A failed or pending payment grants no paid access.
- A paid Pro-to-Premium upgrade preserves the paid-through date. Charge the positive price difference multiplied by the exact remaining fraction of the current period, rounded once to the nearest cent, with half cents rounded up. Use integer monetary arithmetic and server time. At half a cycle, Student Pro to Premium costs R35; Tutor Pro to Premium costs R75. Display amount, effective date and next renewal price before confirmation.
- Downgrades and cancellation take effect at the current paid-through date. Keep already-paid access until then and allow withdrawal of a scheduled cancellation before expiry. No new renewal charge after a confirmed cancellation.
- Do not automatically grant a cash refund merely because a user schedules a downgrade or cancels mid-period. Duplicate/incorrect charges, failed delivery, disputes and any applicable mandatory rights must have a review route. This is an operational proposal, not a waiver of customer rights or a final legal assessment.
- An authorised refund returns through the original funding method where supported. Record it idempotently against the original transaction and reconcile payment/access state. Any change to access must follow the refund decision; refunds must not silently mint lesson credit or rewrite earned commission.
- Lesson cancellation and refund eligibility follows the terms stored with that funded booking. Do not invent a new cancellation window in this decision. Restore the original eligible lesson entitlement or refund the original payment once; preserve attendance disputes and audit history.
- Lock the tutor's commission and lesson quote when funding succeeds. A later subscription change does not reprice funded lessons or rewrite tutor earnings.
- Failed renewal returns to Free at the paid-through boundary, preserving history and funded booking obligations. Starting paid membership during a trial requires an explicit quote showing the trial's end and the new paid period.
- Sandbox renewal simulation does not establish authority for future automatic real debits. Production recurring billing requires separate, recorded customer consent and a verified provider mechanism.

## Production gateway decision and owner

**Selection: deferred. No production payment gateway is selected or enabled.**
**Proposed external onboarding owner: John Fele**, responsible for merchant onboarding, provider commercial terms and approval of go-live costs.

The first release remains sandbox-only. JOH-13 must keep any production money or paid-access activation disabled until a separately accepted provider decision and implementation satisfy:

- ZAR collection and relevant South African merchant eligibility.
- Verified server notifications, signatures, replay protection, idempotency and an independent payment-status lookup; a redirect is not proof of payment.
- Provider-confirmed support for the intended tutor marketplace settlement model, merchant/submerchant verification and recipient onboarding. Do not describe an internal database hold as regulated escrow.
- Refund, partial-refund, dispute/chargeback, failed-payment and reconciliation operations, with documented settlement and payout behaviour.
- A supported, explicitly consented recurring-charge mechanism if auto-renewal is enabled, including cancellation and failed-renewal handling.
- Separation of test/live credentials, accounts, transactions and fund sources. Never promote mock credits, invoices or balances to real money.
- Review of processing costs, payout charges/minimums, refund/chargeback costs, tax treatment, operational costs and any reserve requirements before approving live pricing and margins.
- Secrets confined to the server, no raw card details collected by AeroGen, auditable financial actions and staged rollout/rollback with reconciled balances.

None of these provider capabilities, fees or eligibility conditions has been verified for a named provider. Do not infer provider selection from illustrative links in the original proposal.

## Why this model

Separating memberships from variable-price lessons avoids promising the same funded lesson value for every tutor and format. A software-only trial cannot create a liability for unpaid tutor time. Versioned funding snapshots protect historical lesson terms, and sandbox-only delivery allows the app's flow to be tested while gateway and operating costs remain unresolved.

## Acceptance evidence and next steps

- [x] Read JOH-5, the delivery specification and the current billing controller.
- [x] Prepare explicit proposals for every commercial acceptance criterion, including a deferred gateway decision, named onboarding owner and unresolved cost assumptions.
- [x] Check the proration examples and preserve the existing runtime and legacy terms.
- [x] Owner approved the proposed prices and commissions with the admin change-control condition.
- [x] Record the owner's answer, explicit migration approval and hosted verification; complete JOH-5.

After approval, JOH-8 publishes the versioned catalogue; JOH-9/JOH-10 enforce features and quotas; JOH-11 implements the trial; JOH-12 implements membership transitions; JOH-13 enforces payment boundaries; JOH-14 separates tuition funding. Their own dependencies, including JOH-6/JOH-7 where applicable, remain in force. No dependent issue is advanced solely because this draft exists.

## Owner approval and change-control condition — 21 November 2026

John Fele approved the proposed prices and commission values in the conversation, conditional on administrators being able to change prices and packages with two or three independent approvals. This supersedes the draft's unapproved price status above; it is not a claim of production activation or acceptance of unspecified future commercial changes.

The condition is implemented locally in Admin dashboard → Company actions → Platform settings → Packages & pricing, with database-enforced independent votes, proposer exclusion, revision resets, immutable plan versions and retained contracts. See the backend's docs/membership-catalogue.md for scope, verification and remaining rollout steps.

Hosted activation remains pending: automatic approval review rejected applying supabase/migrations/20261121190421_membership_catalogue_governance.sql to the shared database. No hosted schema, prices, subscriptions or balances changed. JOH-5 remains In Progress until this condition is activated and verified. New software membership features, trial behaviour and entitlement enforcement remain separate tickets. The approved prices are staged for that future rollout, not sold as already-delivered features.

## Final verification — 21 November 2026

The owner approved the specific shared-database migration. It applied successfully; the earlier rejection and pending-activation notes above are historical and superseded by this result. Hosted checks verified the original six prices, the separately staged approved software values, anonymous write denial and MFA-verified staff reads. A two-reviewer publication test rolled back without leaving test catalogue records or notifications. The independent approval and immutable contract rules passed disposable Postgres tests; all 115 backend and 164 frontend tests passed, as did the frontend build, focused lint and isolated mobile/desktop browser checks. JOH-5 and JOH-8 are complete for this implementation. Frontend/backend commit/push and deployment remain pending; software membership features remain later-ticket work.

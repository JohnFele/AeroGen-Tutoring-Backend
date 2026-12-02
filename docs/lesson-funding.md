# Lesson quotes, funding and reversals (JOH-14)

Software membership controls tools and the tutor's financial commission tier. Tuition uses the tutor, teaching format, agreed hourly rate and duration. The current Free/Pro/Premium software offers and Premium trial create no tuition credits, and there is no universal R230 ceiling on a new lesson. For example, R400/hour online costs R400 for 60 minutes; R500/hour in person costs R750 for 90 minutes.

## Booking and funding lifecycle

1. Either participant proposes a lesson. The existing server booking function verifies the offered subject/format, actual mode-specific rate, duration and availability, then records the proposed price. Pending requests reserve no money or credits.
2. The other participant accepts. A genuinely purchased credit that covers the duration may be reserved under the student's account lock. A fully covered credit funds the lesson without a new cash charge. A partial credit reserves its original value and leaves its top-up unpaid. Without a suitable credit, the booking is accepted and clearly awaits full payment. Older package membership never blocks a longer lesson or cash payment.
3. The student reviews a server-issued checkout quote showing the agreed rate, format, duration, full price, purchased credit contribution and exact cash due. Tutor rate changes do not silently reprice an existing request. An immutable quote expires within 15 minutes or at lesson start, whichever comes first.
4. Confirmation accepts only a booking ID, owned quote ID and idempotency key. The server rechecks ownership, lesson status/deadline, credit availability and current tutor financial commission before accepting a private provider attestation. A decline grants no new funding. A changed or expired quote requires a new review.
5. Successful funding freezes the actual payment amount, commission, credit lot and top-up. Already purchased credits are valid funding; a software trial alone is not. A reserved but unpaid top-up has no final commission snapshot until funding succeeds. Subsequent package/rate changes do not alter funded terms.
6. Existing attendance, safety and dispute rules settle the lesson. Two positive responses release net earnings; two negative responses request a refund; conflicting responses retain the hold for authorised support review. The original two-hour cancellation cutoff and unfunded start-time cancellation remain in force.

An automatic credit reservation and explicit checkout serialize on the same student/tutor participant and billing locks. Competing use of the last credit cannot overspend it; the next accepted lesson awaits cash. Repeated confirmations return the original receipt and current booking state. A later replay cannot revive cancelled/refunded funding.

## Purchased credit contracts

`private.lesson_credit_lots` records the originating successful credit-award event, actual units, allowance, maximum duration and money environment. Legacy credits retain the currently recorded R230/up-to-60-minute terms; the rule applies only to those purchases. Future credit contracts have their own stored terms. New software packages award zero units. The post-award trigger imports a legitimate legacy renewal's actual awarded units exactly once.

The migration associates historical outstanding credit debits with genuine lots where possible. It never fabricates missing purchases. Unallocated historical debits still reduce availability, including when later credits are purchased. Existing funded price/commission, cash top-up, payment state and settlement history are preserved. Refunded credits return to their original lot and retain its terms. Different environments cannot supply each other's credits.

Four preflight unpaid sandbox payments without funding entries were all attached to past lessons. They are retained as historical records, with no paid status, replacement income or invented credits. Expired lessons cannot be charged through new checkout.

## Refund reconciliation

`private.lesson_refunds` stores one immutable original reversal per booking. Cash checkout refunds exactly the original cash amount. Package checkout restores the same reserved credit and refunds only the actual paid top-up. Cancelling an unpaid top-up returns the credit and refunds R0 cash.

A refund is complete only after a server-owned provider receipt succeeds. Failure or disabled payments leave funds/credits held and the refund visibly pending. The bounded worker retries pending refunds after their retry timestamp; it runs through the existing 15-minute billing queue, or service-only `public.process_lesson_refunds(100)` for an external scheduler. Errors are isolated per item, retain a SQLSTATE and emit a warning. Reservations remain protected while reconciliation is pending. Unknown/legacy or live providers are held for reviewed provider reconciliation, never treated as successful sandbox refunds.

The original cash/credit reversal posts once. A release cannot overwrite a refund, or vice versa; conflicting final settlements fail with 409 and require a separate reviewed adjustment. An already released payment is not silently refunded from funds that may have been withdrawn. Real-provider chargebacks and adjustments remain part of JOH-44.

## API and UI

- `POST /workspace/bookings/:id/quote` accepts only `{source: 'checkout' | 'package'}`. Quotes are inert reviews and reserve nothing.
- `POST /workspace/bookings/:id/checkout` accepts only `{quoteId, requestId}`; the URL booking must match the quote.
- Booking responses use owner-checked `public.respond_to_lesson_booking`, returning the changed booking, optional payment and own billing snapshot.
- Quote/confirmation clients cannot submit a price, fee, owner, environment, provider or outcome flag. Legacy unreviewed checkout fails closed; the old public response implementation is not callable by clients.

`LessonCheckout` uses shared native validation, required consent, exact amounts on payment buttons, shared alerts, task-level progress and responsive content-shaped skeletons. Only server-confirmed funding updates the UI. `patchLessonWorkspace` and `reconcileLessonFunding` patch the affected owned booking/payment/billing cache without reloading the page or background. Server financial-change timestamps and terminal-state guards reject late stale responses. A payment that finishes after its checkout closes still updates the owned cache and booking, without posting feedback into a different account.

Purchased credit filters use returned contract terms, not package membership or a frontend allowance default. Tutor/student initiation, separate online/in-person rates and recurring booking requests continue through the existing scheduling flow; each accepted recurring occurrence needs its own funding.

## Security and environments

New private tables have RLS, no client/service table grants and immutable contractual/provider records. Explicit public invoker wrappers enter private owner-checked functions; workers are service-only. Client writes to bookings/payments are revoked so direct table mutations cannot forge payment status or price. Direct old response/funding helpers cannot bypass the new flow. Privileged operations retain the actual participant ownership and support authorisation checks.

The provider remains mocked as explicitly approved. `private.sandbox_lesson_receipt` is the server-only adapter; successful immutable receipts, not client booleans, attest test charges/refunds. `sandbox_refund_result` is a private operator/test fault control with no client endpoint. An existing sandbox project cannot become live; the live binding rejects this adapter. No real payment or transfer is enabled.

JOH-44 must implement a chosen provider's signed events, idempotent external operations, independent reconciliation, refunds/chargebacks and an outbox/worker. Do not perform real provider network calls while holding these SQL locks, or promote sandbox receipts/credit lots into live value.

## Deployment and verification

Apply `20261202221432_lesson_funding_contracts.sql` after JOH-12/13, and deploy backend/frontend together. Old checkout clients must refresh because source/outcome-only calls now fail closed. History remains available during deployment. No source commit, push or hosted code deployment is implied by this migration.

Focused tests: `lesson-checkout-api`, `lesson-funding-postgres`, `lesson-credit-contracts-postgres` and `lesson-settlement-boundaries-postgres`; frontend `lesson-checkout-cache` and `lesson-credit-terms`. They cover actual rates, pending spending, trial separation, purchased terms, legacy backfill, declines, expired/stale/wrong-owner quotes, immutable fees, mutual outcomes, support settlement, zero-cash cancellation, refund failure/recovery and direct-write/worker boundaries.

Native PostgreSQL 17 tests verify the last-credit race, simultaneous confirmation and competing release/refund decisions. Five actual-controller/Postgres browser cases at 1440/390px cover student/tutor initiation, cash decline/retry, top-up refund and closing checkout during an in-flight payment. Required consent blocks invalid submission; the background node remains mounted, each flow has one document load, and no horizontal overflow or page errors. Screenshots are inspected in light/dark dashboard themes.

`supabase/tests/lesson_funding_contracts.sql` is the sandbox-only hosted rollback smoke for actual schema constraints/triggers. It creates a temporary future request and date overrides, exercises verified funding and refund recovery, and rolls back all booking, financial, message, notification and availability changes.

Hosted verification completed on 3 December 2026 (SAST): migration `20261202221432_lesson_funding_contracts.sql` is applied to the existing sandbox project. The rollback smoke passed. Normalised original funding records, payments, billing events and all existing credit balances matched preflight hashes. One genuine credit purchase was imported into a stored contract; checkout quotes, provider receipts and refund requests returned to zero. No user data, notifications, conversations or schedule overrides from the test persisted. Code deployment remains separate.

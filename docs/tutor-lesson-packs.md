# JOH-39: tutor-specific funded lesson packs

## Product and funding rules

Students can buy four or eight individual lessons for a named tutor, one format (`online` or `in-person`) and one duration (30, 60, 90 or 120 minutes). Default price is the tutor's current format-specific rate, rounded per lesson, multiplied by quantity. Four physical hours at R400 cost R1,600 without a discount. Tutors alone can approve a discount from 0 to 30 percent or withdraw a combination from future sale. Membership/trial access never awards pack value or discounts commission.

The reviewed quote fixes the tutor name, hourly rate, unit price, total, explicit discount and financial commission. Quotes expire after 15 minutes; confirmation rechecks tutor role, approval, availability to take new learners and current terms. A changed offer requires fresh review. Successful purchases create immutable pack terms, a verified provider receipt and four/eight uniquely numbered units. No expiry or automatic renewal applies. A purchase does not guarantee calendar availability or create a booking.

## Reservation and settlement

Both participants must accept a normal available individual lesson. Acceptance applies the oldest matching funded pack unit before considering legacy credits. A student can also apply a pack purchased after acceptance to an unpaid accepted lesson. Other tutors, formats, durations and group lessons cannot spend these units. Future tutor rate or membership changes never reprice the original unit or its commission.

Reservation takes existing participant and financial locks, then locks the pack/unit. A partial unique index allows at most one non-refunded funding record per unit. Two separate PostgreSQL connections competing for the last unit were verified: one lesson reserves it and the other remains payable. Retry of the same booking or purchase cannot double charge or reserve again.

Each unit funds a normal payment/fund row with source `tutor_pack`, its original gross and frozen commission. Unused pack prepayments are not tutor earnings. Normal attendance/dispute settlement controls release. Existing two-hour cancellation cutoff and staff-review rules remain unchanged. A valid cancellation/refund restores the original unit through the existing settlement path, with zero additional cash refund. Historical refunded reservations remain recorded and the unit can be reused once.

The owner can refund currently available units at their original unit price. Reserved, disputed and released units are excluded. The request includes the reviewed available count; a changed balance requires review. Failed provider refunds remove no units; a new attempt can retry. Successful refund removes only those units, with immutable receipts and owner/request idempotency. Tutor withdrawal or later role changes cannot erase purchased value or prevent an unused-unit refund. New purchases require a current tutor role. Legacy contracts, credit lots and memberships are untouched.

## API and security

- `GET /workspace/lesson-packs`: owned balances and original terms.
- `POST /workspace/lesson-packs/quote`: tutor, format, duration and quantity only.
- `POST /workspace/lesson-packs/confirm`: quote ID and request key only.
- `POST /workspace/lesson-packs/:id/refund`: request key and reviewed unit count.
- `POST /workspace/bookings/:id/pack`: owned pack ID, applied to the caller's accepted unpaid lesson.
- `GET/PUT /workspace/lesson-packs/rules`: own tutor offer terms.

All ownership comes from the caller's JWT and database role. Public wrappers use security invoker; privileged helpers are private, use an empty search path and explicit role/owner checks. New tables have RLS enabled and all direct API-role privileges revoked. Five added private RLS/no-policy advisor notices are intentional: these tables are accessed only through checked RPCs. Anonymous/public executable-definer and authenticated/public executable-definer counts stayed at their baseline. No new unindexed pack foreign keys were reported; fresh supporting indexes naturally appear as unused before real traffic.

The gateway remains mocked through server-controlled sandbox charge/refund outcomes. Browser price, owner, commission or success flags are rejected. The existing financial environment binding blocks sandbox receipts in a live project; purchases are hidden in the frontend while payments are disabled. Real charging requires a verified provider adapter with durable idempotency/reconciliation, not changing a client boolean. Tutor purchase/refund notifications concern another party's activity; no speculative earnings are created.

## Migrations and verification

Applied to sandbox project `kthvlatelonjdlhsagcu` on 12 December 2026:

| Local migration | Hosted version |
| --- | --- |
| `20261212153509_tutor_specific_funded_lesson_packs.sql` | `20261212155236` |
| `20261212155936_tutor_pack_role_eligibility.sql` | `20261212160012` |

- Full backend suite: 427 passed; frontend: 245 passed. Production build and focused ESLint passed; existing Vite large-chunk warning remains.
- Native PostgreSQL/actual React browser runner: 16 checks passed, zero browser exceptions, including last-unit concurrency, required controls, consent/confirmation, refund cancellation, balance patches without background remounting, and mobile layouts.
- `tests/fixtures/lesson-packs-hosted-smoke.sql` passed after both migrations. It tests real quote/purchase/acceptance, R1,200 partial refund, cancellation restoration, R400 final refund and no duplicate cash/legacy credits. All changes roll back; synthetic account count and pack row count remained zero.
- Focused SQL tests cover changed rates/commission, wrong format/duration, trial separation, failed charge/refund, stale quotes, tutor withdrawal/role changes, unauthorized calls and used-unit refund exclusion.

Source remains uncommitted. Roll out database changes before dependent application code. Preserve pack/unit/payment/receipt history during rollback; pause new financial actions and forward-fix rather than dropping funded ledgers. JOH-40 is a separate legacy reconciliation task and remains Backlog.

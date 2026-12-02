# Verified subscription lifecycle (JOH-12)

Membership is software access, separate from lesson money. The provider remains the server-controlled sandbox adapter approved for this release. No live charge, bank transfer or real-provider webhook is enabled; provider integration remains JOH-44.

## Account transitions

- Purchase: a verified, complete student or approved tutor reviews a server-issued quote, explicitly consents, and confirms it. Only a successful immutable provider receipt activates paid access. A declined payment preserves existing access and the trial, if any.
- Upgrade: a higher tier starts after a confirmed payment. The quote charges `max(0, new price − contracted old price) × remaining cycle seconds / total cycle seconds`, rounded to cents. The original renewal timestamp remains unchanged. At half of the R79 Pro cycle, R149 Premium costs R35 for the remainder.
- Downgrade or cancellation: no immediate subscription charge. Current paid access continues to the original paid-through timestamp; the selected lower package or Free applies then. Students can preview the effect on subject plans/goals and save which records to keep. Archiving preserves evidence, history, funded lessons and purchased credits.
- Keep: remove a scheduled downgrade/cancellation before the paid period ends, without starting a new cycle or charge.
- Renewal: the original due timestamp identifies one invoice. Success pays for the next exact 720-hour cycle anchored at that timestamp. A scheduled downgrade renews into its selected tier only after confirmed payment. Previously funded lesson prices and commission snapshots never change.

## Failed renewal and recovery

A failed or unavailable renewal creates one past-due cycle. The last paid **software** package and learning capacity continue for exactly **168 hours from the original due timestamp**, including when the browser and worker are stopped. Financial terms follow Free after paid-through: the buffer does not grant paid commission discounts, lessons, new credits, cash or payout value. Existing purchased lesson credits remain usable under their original rules.

The dashboard notice and review pages show the overdue amount, exact SAST deadline and recovery/cancellation links. Automatic attempts are at most daily, bounded by the same deadline; repeated failures and reads cannot extend it. Successful recovery before the deadline funds the original invoice once and preserves its renewal anchor. Recovery cannot start a fresh 30 days from the recovery date. Cancelling an unpaid renewal explicitly ends its temporary buffer immediately.

If still unpaid at the deadline, software access returns to Free and excess learning records become read-only. Permission/quota checks use the current server clock even without a worker. The next billing read or worker persists the expiry and one expiry notice. Trial expiry and voluntary paid-through cancellation never receive renewal grace.

Automatic past-due, recovered-renewal and expiry notifications are deduplicated by cycle/stage. Own purchase/cancellation/recovery confirmations use the task result/receipt instead of redundant notifications. Existing notification preferences still apply.

## API and trust boundaries

- `POST /workspace/billing/subscription/quote`: `{plan}` for an offered package, or `{}` to recover the account's overdue invoice. No client price, owner, environment, outcome or timestamp is accepted. Quotes last at most 15 minutes and never extend beyond the relevant paid/grace boundary.
- `GET /workspace/billing/subscription/quotes/:id`: read an owned quote, including its consumed receipt after a lost confirmation response.
- `POST /workspace/billing/subscription/confirm`: `{quoteId, requestId}`. The server compares the account version and current offered catalogue before creating a receipt. Changed or expired quotes require a new review. Duplicate confirmations return the original event and current account state; they never reapply old access.
- `GET /workspace/billing/subscription/receipts/:id`: owned purchase, upgrade, renewal, recovery or scheduled-control receipt.

Reviewed terms, cycle deadlines and provider receipts are immutable. All charge/renewal/confirmation paths share the account billing lock. The worker and a simultaneous explicit recovery cannot fund an invoice twice. New private tables have RLS and no client/service table grants. Public request wrappers are invokers over private owner-checked definers. Clients cannot call charge/renewal helpers; the bounded worker wrapper is service-only. Admin accounts cannot buy or assign another account's package.

An applicant or tutor whose approval is withdrawn retains a narrow account-control route for cancellation and receipts. Checkout/recovery and the tutor dashboard still require approval. Paused payments do not prevent a zero-cost cancellation/downgrade control action.

The frontend waits for verification before granting access. It patches only the owner's billing/entitlement caches and refreshes affected learning data while retaining existing content. No document reload, full-screen spinner or optimistic paid grant is used. Account switches and unmounted review pages cannot navigate using a late response. Forms retain shared validation, required consent and inline errors. Quote skeletons follow the two-column desktop/stacked mobile review layout.

## Operations and rollout

Apply `20261202205118_subscription_lifecycle.sql`, then deploy backend and frontend together. Legacy client-calculated confirmation RPCs now reject new requests with “Review a server-issued subscription quote”. Old checkout clients must refresh to the new build. No existing membership, funded lesson or historical event is rewritten by the migration; new quotes/cycles begin empty.

The existing `aerogen-billing-queue` cron job invokes `private.process_billing_queue()` every 15 minutes. Its subscription portion now calls `private.process_subscription_renewals(100)`; lesson/dispute handling is preserved. A bounded external scheduler may call service-only `public.process_subscription_renewals(100)`. The worker skips locked owners, isolates per-owner errors and logs SQLSTATE warnings. Review repeated errors and past-due cycles with failed retries. Keep the public API/backend and database schema in sync during rollback; disabling payment mode prevents new money operations while retaining cancellation and records.

## Verification

- `tests/subscription-{quotes-api,quotes-postgres,lifecycle-postgres,boundaries-postgres}.test.mjs`: owner/outcome validation, R35 proration, immutable cycle anchor, failed/repeated/recovered renewals, exact cutoff, stopped-worker quotas, preserved history and funded fees, legacy credit awards once, trial/cancellation exclusions, stale/expired quotes and worker grants.
- Native PostgreSQL 17 simultaneous confirmations produce one provider receipt/charge; automatic retry racing explicit recovery funds the original invoice once.
- Six real-controller/PostgreSQL browser cases cover student/tutor purchases, declines/retries, upgrades, paid-through cancellation and recovery at 1440/390px. Consent validation blocks submission; cached billing loads once per flow, with one document load, no horizontal overflow and no page errors.
- `supabase/tests/subscription_lifecycle.sql` is a sandbox-only hosted rollback smoke. It exercises actual hosted constraints/triggers and leaves no charges, subscription changes, notices or learning changes behind.

Hosted verification completed on 2 December 2026: the migration is applied to sandbox project `kthvlatelonjdlhsagcu`. The hosted rollback smoke passed; quotes, cycles, receipts and notice-log rows returned to zero. Normalised memberships, billing events, payments and lesson-fund fingerprints matched the preflight values. The existing billing/lifecycle cron jobs remain active. Backend/frontend deployment is still required; no commit, push or hosted code deployment was requested in this turn.

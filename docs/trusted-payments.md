# Trustworthy financial flows with a sandbox provider

JOH-13 foundation: financial domain rules are real; the external provider is mocked.
No provider has been selected or connected, and this is not a live payment launch.
The owner confirmed the provider remains mocked for this phase. Project isolation, startup handshakes and production bootstrap rules are implemented in [environments.md](environments.md); verified live-provider integration remains a separate future release.

## Trust boundary

- Clients submit an amount and idempotency key for their own tutor account. They cannot supply an owner, environment, provider, paid status or success flag.
- The database checks the authenticated, email-verified, complete and approved tutor profile. Administrators cannot withdraw another user's funds.
- Released, paid sandbox lesson funds supply the balance. Held/disputed funds and unverified historical providers cannot supply it. Successful historical sandbox payouts are imported and deducted once.
- Requests reserve the balance inside the same owner transaction lock used by billing. Queued, processing and uncertain requests all reserve funds. A failed confirmed transfer releases the reservation; a confirmed paid transfer consumes it once.
- Payout identities, amounts, currency and environments are immutable. State history is append-only; final receipts cannot be rewritten. Audit history survives retries. Account deletion still follows the platform's existing retention/deletion policy; a live launch must establish statutory financial-record retention.

## Provider contract and reconciliation

`private.sandbox_payout_adapter` is the replaceable provider boundary. It submits or looks up a transfer using the payout UUID as its unique provider key and returns a reference, status, exact amount and ZAR currency. One receipt exists per payout. A timeout retains the reservation; reconciliation retrieves the existing receipt instead of creating another transfer. This SQL mock does not perform network I/O or verify real provider signatures.

The worker `private.process_payout_queue(100)` runs every minute when pg_cron is available. The service-only `public.process_payout_queue` supports an external scheduler. Each request serialises on the owner lock before the payout row lock. Invalid receipts remain reserved; worker failures retain a SQLSTATE, retry timestamp and attempt count, emit a server warning, and do not stop other payouts. Historical uncertain records require manual reconciliation and are never automatically resubmitted.

Terminal provider notifications are sent once, according to the user's payment notification preferences. Request acknowledgements use local alerts. The worker continues when the browser closes. The own-account status endpoint can also reconcile; it is not a user-controlled outcome endpoint. Status lookups have a separate rate limit from payment requests.

## API

- `GET /workspace/billing/payouts`: own summary and latest 25 requests.
- `POST /workspace/billing/payouts`: `{cents, requestId}`; reserves released funds. Minimum R100 remains the existing rule. Same key and amount return the original request; a changed amount conflicts.
- `POST /workspace/billing/payouts/:id/refresh`: empty body; server-owned provider lookup. Another owner's request returns 404.
- Subscription and lesson checkout accept only server quote IDs and request keys, with lesson quotes bound to their URL booking. Client outcomes, prices and ownership overrides are rejected. See [subscription lifecycle](subscription-lifecycle.md) and [lesson funding](lesson-funding.md) for transitions and reconciliation.

Frontend confirmation precedes a financial request. Task feedback uses shared alerts and form validation. Funds are never optimistically granted or transferred. Responses patch only the owner's payout/billing caches; lesson rows remain intact and no page reload is required. Status checks run every 15 seconds while requests are pending; the worker provides independent completion.

## Environments and operational controls

`private.financial_runtime.mode` accepts only `sandbox` or `disabled`. All legacy demo/mock/sandbox payments are explicitly labelled sandbox; other provider records are quarantined as `legacy_unverified`. Existing records cannot change environment. Inserts of live records fail closed. No API, admin setting, redirect or boolean can enable live mode or promote simulated balances into real money.

Only a privileged database operator/test fixture can set `sandbox_charge_result` or `sandbox_payout_result`. These controls have no client grants or public configuration endpoint. Default charge outcome is `succeeded`; default payout outcome is `paid`. Payout fault scenarios are `failed`, `processing` (five-second delay) and `unknown_once` (receipt saved, first response lost). They test financial rules without simulating a real bank account. Setting mode to `disabled` prevents new financial writes/transfers while preserving reservations/history; deliberate resumption requires operator action.

## Deployment and live-provider work remaining

Apply the trusted sandbox payout and subscription-lifecycle migrations and deploy frontend/backend together. Old outcome-selecting payout and renewal entry points are revoked. Existing subscriptions, financial rates, lesson credits and lesson settlements are not replaced or repriced. Sandbox payments still exercise the actual domain flow; they do not become live funds. JOH-12 implements a seven-day software-only renewal buffer, verified proration and paid-through control actions.

Before enabling real transfers, select a provider supporting the required South African/ZAR marketplace, subscription and settlement model. Implement its verified payout destination/identity requirements, signed server events with raw-body verification, replay protection, outbound request idempotency, independent reconciliation and refund/chargeback recovery. Use an outbox/external worker rather than holding a database transaction across network calls. Establish immutable live payment attestations, environment-scoped funding/credit balances, provider permissions, finance access controls, monitoring and retention. Only then add a reviewed live adapter and configuration path. Reuse the domain request/ledger/state machine; replace the sandbox adapter, never reinterpret historical test funds.

## Verification

Hosted migration `20261202172433_trusted_sandbox_payouts.sql` was applied on 2 December 2026. Sandbox mode and the minute worker are active. The hosted rollback smoke in `supabase/tests/trusted_sandbox_payouts.sql` passed: one request/receipt/debit under replay, confirmed reservation and client/worker privileges. It left zero payout requests, receipts or history rows behind. Subscription, billing-event and lesson-fund fingerprints are unchanged. Environment backfilling touched payment `updated_at` through the existing timestamp trigger; payment statuses did not change, and the existing notification trigger ignores updates without a status change.

Security checks completed with no new payout-related warnings. Existing broader checks remain: public or signed-in SECURITY DEFINER RPCs require intentional access review ([Supabase linter guidance](https://supabase.com/docs/guides/database/database-linter?lint=0029_authenticated_security_definer_function_executable)); leaked-password protection is disabled ([password protection guidance](https://supabase.com/docs/guides/auth/password-security#password-strength-and-leaked-password-protection)). The new payout API uses invoker wrappers, private owner-checked definers and explicit grants. This is not a full-platform security clearance.

- PostgreSQL tests cover reservation/replay, existing withdrawals, excluded held/disputed/unverified income, cross-owner/role checks, failure release, unknown response reconciliation, receipt mismatch, worker retries, immutable history and disabled/live guards.
- Direct subscription RPC tests prove a caller boolean cannot choose the result. API tests reject financial ownership/status/environment overrides.
- Native PostgreSQL simultaneous requests and retries prove no overspend, one receipt and one debit.
- Desktop/mobile browser tests use real controllers and isolated PostgreSQL, proving inline validation, queued/confirmed/declined states, cache-only updates and no navigation reloads.

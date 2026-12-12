# JOH-40: audited legacy transition

## Preserved state

This transition records original contract/plan snapshots and funded credit-lot terms without rewriting them. It never changes a subscription, awards credits, reprices tuition, converts sandbox balances to live value, modifies accepted bookings or grants a Featured award. Unverified legacy credit lots are retained as unverified, not converted into spendable value. Existing owner-controlled plan changes, protected receipts and membership-catalogue approval rules remain authoritative.

`private.legacy_transition_report()` is read-only and deterministic. It reports aggregate row counts/digests for plans, memberships, billing events, bookings, payments, funds, purchased lots, editorial selections, pack ledgers and provider receipts; original flagged tutor provenance; units per environment; and blocking anomalies. Missing/mismatched purchase lots, overdrawn lots, unmatched active credit debits and mismatched owners/environments/credit values block application. No unknown allowance is guessed and no missing purchase is invented. Operators must investigate anomalies before retrying.

Application takes a reviewed fingerprint, a request UUID, a transaction-scoped advisory lock and fixed-order table locks. A stale fingerprint rejects the operation. Mapping records and raw-flag archival occur in one transaction. Before/after protected digests and credit totals must match exactly; any mismatch raises and rolls back the mappings and flag changes. A single immutable `joh-40-v1` run makes retries idempotent. This is a one-time transition, not a recurring maintenance job.

## Featured provenance

An old profile flag is captured as provenance with no reviewer, no evidence and no granted award. Demo and non-tutor records are marked excluded. Genuine tutor records require fresh review through the existing staff Featured queue (All/Unselected) and tutor management's Featured review action. The review response includes `legacyTransition`; the existing modal explains it as passive information. The captured review status describes the import, not a current editorial decision. Current selections and their history remain in the existing audited workflow.

Raw flags are cleared after capture. Independent staff review, current eligibility, evidence, unpaid selection and maximum 30-day expiry are still enforced by JOH-31–34. An imported flag cannot renew or activate a badge. Existing genuine awards remain unchanged and continue to expire under that policy.

Only affected genuine accounts receive in-app notices: legacy contract holders are told their terms are preserved, and genuine legacy-flag holders are told fresh review is needed. Demo flags produce no editorial award or user notice. No external email is sent.

## Operator commands and permissions

Run from the backend with the existing **server-only** environment configuration:

```text
node scripts/reconcile-legacy.mjs
node scripts/reconcile-legacy.mjs --apply --expected=<reviewed fingerprint> --request=<uuid>
```

The default is dry-run; application requires an explicit fingerprint and request key. Output contains aggregates, hashes and run metadata, not credentials or individual financial records. `--help` runs without making a network request. Do not put the service key into the frontend or command line.

Public RPCs `legacy_transition_audit()` and `apply_legacy_transition(text,uuid)` require both EXECUTE permission and a service-role JWT. They are narrowly granted security-definer worker wrappers because service_role intentionally has no general private-schema USAGE; private helpers and tables remain inaccessible to API roles. Staff browser accounts cannot run the transition or use it to assign packages. New tables have RLS enabled, direct grants revoked and immutable audit triggers.

Deploy the schema before dependent frontend code. If a reconciliation fails, the transaction rolls back. After a successful transition, preserve the immutable records and forward-fix; do not drop original financial or editorial histories to undo application code.

## Applied result, 12 December 2026

Local migration `20261212205737_legacy_contract_reconciliation.sql` is hosted as **20261212210546** in sandbox project `kthvlatelonjdlhsagcu`.

Read-only audit found four membership records (three earlier contracts), two funded credit lots totalling 24 sandbox units, two demo Featured flags and no blocking financial discrepancies. A rollback-only hosted test passed before application. The reviewed application archived both demo flags, captured four contract/two credit/two flag records, created no award, kept all protected financial digests and all 24 units unchanged, and sent three affected-account package notices. Run ID: `8276e5e2-670c-40c4-affc-1be2faffbacc`.

## Verification

- Full backend suite: **437 passed**; frontend suite: **245 passed**. Frontend build, focused ESLint, CLI help and whitespace checks passed. Existing Vite large-chunk warning remains.
- PostgreSQL tests cover deterministic/no-write dry run, stale fingerprints, mismatched purchase proof, rollback after deliberately introduced protected-record mutation, old contract IDs, accepted bookings, mixed sandbox/unverified lots, demo exclusion, exactly-once notices, immutable records and role denial/service access.
- `supabase/tests/legacy_transition_rollback.sql` passed on the real schema before the committed application. Its entire operation rolls back.
- Actual public worker audit/application were exercised with service-role permissions through Supabase SQL. The local CLI HTTP dry run encountered `TypeError: fetch failed` in this runner; direct HTTP connectivity from the eventual operator host remains to be checked. This did not block the independently verified database transition.
- Security advisors reviewed: only two expected private RLS/no-policy INFO notices were added; public anonymous/authenticated executable-definer counts remain at baseline. No private-schema grants were broadened.

JOH-41 remains separate: the comprehensive role/tier/trial/consent/payment/storage/direct-RPC and concurrency verification matrix. This transition does not implement or claim completion of that wider release check. Source changes await commit/push.

# Versioned membership catalogue and independent approval

## Current release — 22 November 2026

The owner explicitly requested **Activate simulated subscriptions too**, superseding the read-only upcoming-card approach. Free / Pro / Premium are now the actual current offers, with versioned billing IDs, approved prices, zero tuition credits, learner-wide capacity metadata and tutor commission. Public Pricing uses the site's original rounded gradient cards; dashboard Pricing uses its existing compact cards. The separate preview component and Coming soon labels are removed. Site plan links preserve the selected versioned package through the dashboard into the correct review/payment page.

Migration `supabase/migrations/20261122044148_activate_software_membership_sandbox.sql` is applied. It publishes the explicitly owner-approved initial software release, records an owner-activation audit entry (without inventing administrator votes), preserves every historical plan row and paid membership, and enables **sandbox only** in the private catalogue singleton. This flag accepts only disabled/sandbox, not production. All payments remain the existing simulated gateway. Paid-contract fingerprints before/after hosted activation matched; no purchase was made against a real user's account for verification.

Free accounts follow the new free offer when their existing billing read synchronises; existing paid users keep their contracted version/price/commission, or explicitly choose a current package. Legitimately purchased credits remain in the ledger. Failed simulated purchases do not grant a paid plan; successful ones select the chosen real versioned offer and grant no tuition credits. JOH-12 adds immediate verified prorated upgrades, paid-through downgrade/cancellation, and fixed seven-day unpaid-renewal software access; see [subscription lifecycle](subscription-lifecycle.md).

Future software edits retain the two/three independent exact-revision approvals, MFA, proposer exclusion, stale-release checks and immutable contracts. `softwareReady` in the admin response now means permitted sandbox catalogue publication, **not** completed feature enforcement. Disabling the private sandbox switch blocks software publication/purchase. Editing benefit text or limits does not implement a feature or access check.

Validation: 126 backend tests, 168 frontend tests, focused ESLint and production build passed. Eight isolated Chrome cases cover public/student/tutor/admin at desktop/mobile, public light/dashboard dark styling, no horizontal overflow or Coming soon labels, correct versioned plan links, and actual checkout SQL with declined/approved results and receipts. Eight test payments run only in disposable Postgres. Historical contracts, zero new lesson credits, independent future software publication, wrong-price quote rejection and disabled-mode denial have focused SQL tests. Frontend/backend code deployment is still required.

This delivers the package cards and simulated selections. Entitlement enforcement, personal-plan/guardian work, trial activation, advanced tools, production gateway and audited Featured selection remain their implementation tickets; they are not marked complete by catalogue activation. The earlier preview/blocked-publication notes below describe the superseded rollout stages.

## Location and workflow

Admin dashboard → Company actions → Platform settings → Packages & pricing.

An administrator copies the active release, edits the package prices, names, descriptions, lesson credits, commission and displayed benefits, and chooses two or three independent reviewers. Saving keeps the release private. The proposer submits it and other administrators review the complete revision and its differences from the active catalogue. The final required approval publishes it atomically. Three approvals require four staff accounts including the proposer.

The proposer cannot vote. Votes are tied to the exact revision. Editing a submitted release increments its revision, returns it to draft and invalidates earlier approvals. A rejection closes that release; copy it into a corrected draft. A stale release based on an older active catalogue must be rebased before publication. Votes from accounts that are no longer staff do not count. All staff operations require the existing verified MFA session in both Express and database checks.

## Packages and contracts

Each publication inserts new immutable billing-plan IDs and retains old ones. Current and scheduled subscriptions continue to reference their original versions, including their renewal price, lesson-credit allowance and tutor commission. Purchased credit awards and already funded lesson prices are not rewritten. New package selections use the current catalogue. An old paid contract can be kept or cancelled; it is not offered to new subscribers.

Free accounts follow the current free package for future operations. Previously funded lesson fees remain fixed. Package keys identify offerings across versions; versioned plan IDs identify actual contracts.

Names, descriptions and benefits are editable content, not an entitlement engine. Changing a sentence cannot implement or grant software features. Numeric prices, lesson credits and commission are connected to the existing billing ledger. Core support and security stay available irrespective of plan content.

JOH-5's approved student R0/R79/R149, tutor R0/R149/R299 and commission 15%/12%/10% are published for simulated checkout with zero tuition credits. Future releases are independently reviewed. Catalogue capacity metadata describes the approved package contract; its enforcement remains separate work and is not activated by text edits.

## API

- GET /site/membership-catalogue: published catalogue only; no proposals, votes, staff names or audit notes.
- GET /admin/membership-catalogues?page=1: current catalogue plus five releases per page.
- POST /admin/membership-catalogues: save a new proposal; body catalogue and optional requestId.
- PUT /admin/membership-catalogues/:id: revise an owned draft; body catalogue and revision.
- POST /admin/membership-catalogues/:id/review: body revision, action (submit/approve/reject), and review reason for votes.

## Historical upcoming preview — superseded by sandbox activation

JOH-5, JOH-6 and JOH-7 have owner policy approval. The public Pricing page, student/tutor Pricing pages and admin Packages & pricing now show the approved Free / Pro / Premium comparison, learning capacities, separate tuition, feature-only trial exclusions and unpaid editorial Featured policy. These appear as **Approved · Coming soon**. They are not checkout offers and have no purchase or trial-activation action.

The catalogue response adds `approvedPreview` with `status: approved_upcoming`, `purchaseEnabled: false`, six packages and trial/Featured policy metadata. Commercial amounts come from the original software approval's immutable bootstrap audit snapshot through a restricted public-field projection. Live draft edits, private review reasons, proposer identities, votes and audit details are never returned. The backend applies the approved policy copy/capacities to that snapshot. No frontend fallback price list is used. If the snapshot is absent or invalid, the preview is omitted rather than fabricated.

This is a read model for the recorded owner decision, not a second mutable offer catalogue. Future customer offers still require the normal two/three independent admin approvals and the entitlement/billing rollout. An admin's unapproved draft cannot change the preview. When the live catalogue is eventually a software model, this historical preview is omitted; the offered plans remain the source for current purchases.

Migration `supabase/migrations/20261121205047_approved_membership_preview.sql` extends only the existing private public-catalogue getter. The public invoker wrapper, private-table denial, monetary functions, published plan IDs and current subscriptions remain intact. It was applied and verified anonymously on the hosted project. The six current legacy offers still exist unchanged. No trial timer, capacity enforcement, fee change or Featured award is activated by this display change.

Verification: all 120 backend tests and 167 frontend tests passed, with focused lint and the production build. Actual-migration disposable Postgres tests verify anonymous preview access, private audit denial, no mutable-draft leakage and existing contract/independent approval protections. Eight isolated Chrome checks exercise public/student/tutor/admin screens at 1440px and 390px, keep public pages light and dashboards dark, assert no preview purchase links/writes or horizontal overflow, and use actual migration output with the backend model as their data fixture. Browser transport is mocked; this is not a payment-provider integration test. Frontend/backend application deployment is still required.

Private tables have RLS enabled and no client table grants. Public invoker RPCs delegate to private privileged functions that recheck current staff membership and MFA. Votes have a unique catalogue/revision/actor key. One singleton row serialises publication; an immutable-plan trigger rejects updates/deletes. Draft request keys safely replay the same create payload and reject reuse with different content. Submit and vote retries do not duplicate audit entries or notifications.

The public site, dashboard comparisons and checkout consume the database version rather than duplicated marketing prices. Generated commission/credit benefit text derives from numeric fields. Current legacy plans remain separately available to their owner. UI saves reconcile only affected catalogue state without refetching the background. Every mutation uses the shared confirmation dialog; all editor fields use shared form validation and native constraints.

## Deployment status and order

The owner explicitly approved the specific migration after the initial automatic-review rejection. It was applied to the connected Supabase project on 21 November 2026. Hosted checks verified the published legacy catalogue, unchanged existing prices, private admin access and the staged software baseline. A transaction-tested two-reviewer publication and audit trail rolled back fully, leaving only the original two catalogue records and active version 1. Frontend/backend code is complete locally; commit/push and application deployment are still pending.

Migration: supabase/migrations/20261121190421_membership_catalogue_governance.sql.

It adds four private catalogue/vote/audit tables, appends catalogue metadata to existing billing plans, imports current plans without changing prices and stores the approved future draft. It replaces sync_membership, change_membership, fund_accepted_booking and my_account_billing only to choose versioned offers and preserve contract lookups. It does not charge, refund, pay out, migrate account balances or enable a production payment gateway.

Apply the reviewed database migration first, verify anon/staff access and the published six-plan import, then deploy the matching backend and frontend together. Do not deploy the frontend alone: catalogue reads deliberately fail closed rather than showing stale hardcoded prices.

## Verification

- Backend: node --test tests/*.test.mjs.
- Frontend: node --test tests/*.test.mjs; npm run build; focused ESLint on changed modules.
- tests/catalogue-postgres.test.mjs runs the actual migration in disposable PGlite Postgres against minimal fixtures. It verifies two/three independent approvals, self-vote rejection, stale revisions, rebase conflicts, staff removal, immutable legacy prices, direct-RPC authorization, private-table access and safe retries.
- The local browser harness uses mocked admin transport and the real editor, shared validation and confirmation providers. It verifies exact cents, invalid required fields, saving, submission, approval, no background refetch, mobile dark appearance and no browser errors. Hosted SQL smoke and rollback-only approval tests additionally verify the deployed database. Browser transport remains mocked; no real financial flow is claimed.

PGlite is a pinned development-only dependency; the production server receives no new runtime dependency.

## Recovery

Before publication, revise or reject a proposal; it cannot change live terms. After publication, copy an earlier catalogue into a new release and obtain normal independent approvals. This preserves all contract and audit records.

Do not delete plan versions, rewrite subscriptions, remove audit tables or restore a catalogue-unaware billing build after versioned contracts exist. For a technical incident, use the existing maintenance controls while deploying a reviewed compatible fix; retain the versioned database records. Production money remains a separate gateway rollout.

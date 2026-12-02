# Sandbox and production data separation

JOH-13 scope confirmed on 2 December 2026: keep the provider mocked and complete production safeguards/environment isolation. Live provider integration and activation remain a later release (JOH-44). JOH-12 adds verified prorated upgrades and a fixed seven-day unpaid-renewal software buffer; see [subscription lifecycle](subscription-lifecycle.md).

## Physical boundaries

Use a separate Supabase project for live data, with its own Auth users, database, Storage, keys and JWT issuer. Development/test/staging use sandbox projects. The existing `kthvlatelonjdlhsagcu` project remains sandbox; its current accounts, bookings, subscriptions and simulated financial records are preserved. No existing test money is converted to real funds.

The migration adds an immutable project instance ID and data environment. A populated sandbox cannot become live. A privileged operator can call `select private.bind_live_environment();` only after applying migrations to a **separate empty project**, before any accounts or operational data are created. Bootstrap locks operational tables against concurrent signup/funding, disables payments and refuses any existing Auth users, profiles, bookings, payments, memberships, billing events, lesson funds, trials or payouts. It cannot be called by ordinary users or service-role API clients. Live cannot revert to sandbox.

The database blocks the sandbox provider and demo markers in live projects, including trusted Auth app metadata, profiles and tutor profiles. Existing financial-environment tags remain immutable. Seed SQL checks the database environment before inserting anything; verification scripts also check their target. Reference curricula, published resources and approved package definitions are configuration, not simulated money, and remain available in both environments.

## Configure deployments

| Deployment | Backend NODE_ENV | Backend APP_ENVIRONMENT | Frontend VITE_APP_ENVIRONMENT | Database binding | Payments |
|---|---|---|---|---|---|
| Local development | development | development | development | sandbox | Server-controlled mock |
| Automated isolated tests | test | test | test, in development mode | sandbox | Mock/fault fixtures |
| Hosted preview/staging | production | staging | staging | sandbox | Server-controlled mock |
| Production | production | production | production | live, separate project | Disabled until verified provider integration |

For the currently connected mock deployment, configure Render `APP_ENVIRONMENT=staging` and Netlify `VITE_APP_ENVIRONMENT=staging`. Keep each deployment's Supabase URL/publishable key paired to the same sandbox project. Frontend `VITE_ENV=development` selects `VITE_BASE_URL_DEV`; otherwise `VITE_BASE_URL_PROD` is selected. Set this to `production` for the hosted staging build, pointing to the staging Render API. Vite replaces variables at build time, so rebuild after changing them. Existing local `.env` files are not overwritten; `.env.example` documents the required values.

`NODE_ENV=production` controls server/runtime optimisation, while `APP_ENVIRONMENT` selects the data trust boundary. A hosted sandbox must explicitly declare staging. The production frontend and backend refuse sandbox projects; non-production refuses live projects. Production cannot silently default to mock payments. Hosted origins require HTTPS; only non-production loopback endpoints permit HTTP.

Backend startup reads `public.deployment_environment()` anonymously, validates it and refuses to listen on mismatch. `GET /api/v1/runtime-environment` exposes only verified app/project metadata, not secrets or users; it is available before maintenance/platform gating. Successful reads are deduplicated/cached for 30 seconds. Failures have no permissive fallback.

Before loading routes/Auth, the frontend compares the API environment and Supabase project origin with a direct anonymous Supabase metadata response, including the immutable instance ID. A mismatch or unavailable check shows shared retry feedback and does not mount the authenticated app. It runs once at startup; ordinary navigation and payout updates do not repeat it or reload the document. API/client bodies, headers and redirect parameters cannot choose the backend's environment.

## Current mock-only financial behavior

The server owns simulated subscription/renewal/lesson/payout results. Sandbox-only requests exercise real ownership, validation, reservation, idempotency, history and reconciliation. Live projects cannot create simulated payment/billing rows or payouts. Their UI suppresses financial acceptance/checkout, package-change actions and simulated income statements; personal profiles, learning trials and support remain available. No webhook or browser-return handler can grant paid access—there is no live provider path yet.

## Release checklist

1. Apply the environment-isolation migration to sandbox and test it there.
2. Set current hosted mock deployments explicitly to staging before deploying this code.
3. For a live release, provision a distinct project and apply **schema migrations only**, without `supabase/seeds/live_demo.sql`, old data dumps or mock accounts. Bind it live while empty. Configure Auth providers, email, storage and allowed URLs for that project separately.
4. Point production backend/frontend to that project's paired URL/key and to each other's production endpoints. Test the startup handshake and rejection of sandbox targets.
5. Keep live payments disabled until a selected provider's signed events, payout destinations, reconciliation, retry/ordering behavior and ZAR/marketplace capabilities are verified. Implement a reviewed provider adapter/outbox; never rename or copy sandbox financial records into live balances.

Do not run historical fixture SQL against production. Do not copy real customer data into development. This change neither provisions paid infrastructure nor deploys Netlify/Render settings automatically.

Primary guidance: [Supabase environment management](https://supabase.com/docs/guides/deployment/managing-environments).

## Verification evidence

Migration `20261202175522_deployment_environment_isolation.sql` is applied to the current sandbox. Complete backend/frontend suites passed (186 and 182 tests), with changed-file lint/build checks. Native PostgreSQL 17.12 tests proved that concurrent signup prevents live bootstrap and concurrent demo seeding waits for bootstrap and is then rejected. Browser checks covered sandbox, production/live-disabled, and mismatch/retry at 1440 and 390 px, with no document reload, horizontal overflow or console errors. Existing profile/payment/billing/membership/settlement fingerprints are unchanged. Supabase security checks completed with the same existing warnings documented in `trusted-payments.md` and no new warnings.

Use `node scripts/verify-environment.mjs` for anonymous read-only verification with the backend's configured environment. The hosted SQL rollback smoke is `supabase/tests/deployment_environment.sql`.

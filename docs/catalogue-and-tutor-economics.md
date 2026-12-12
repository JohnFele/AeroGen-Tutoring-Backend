# JOH-37 / JOH-38: catalogue delivery and income records

Local migration: `20261212141716_catalogue_delivery_and_tutor_economics.sql`.
Applied to sandbox project `kthvlatelonjdlhsagcu` as hosted version `20261212143251` on 12 December 2026.

## Catalogue

The existing approved catalogue remains authoritative for prices, 30-day terms, limits, inclusion, and commissions. The public projection now supplies a delivery manifest: known implemented feature policies plus whether each tutor library tier has published tutor-facing content. It exposes no private learner or owner data. No plan, contract, price, financial mode or subscription is rewritten by this migration.

Public and dashboard cards share the frontend marketing mapper. Unknown feature copy stays hidden until explicitly mapped to shipped functionality; adding a new product capability therefore requires its implementation and delivery mapping, not merely new promotional text. Combined library/report benefits are split so withdrawing library content does not hide an independently implemented report tool.

## Owner-only economics

`GET /workspace/billing/economics` calls the argument-free `public.my_tutor_commission_economics()` RPC with the caller's JWT. The private security-definer projection verifies tutor role and platform policy, uses an empty search path, and joins payments, fund records and bookings for that tutor in the bound database financial environment. Anonymous access and account substitution are denied. It does not require a paid tier. Historical statement/payout reads remain accessible if tutor approval is withdrawn; new payout requests retain the existing approval rules.

Amounts are integer cents. Held, released and disputed sums are disjoint original net payment values; refunded payments and cancelled/declined bookings are excluded. Monthly held/released totals use the lesson's SAST month. Released totals are cumulative earnings before completed/reserved payouts, not a spendable balance. Original payment commission and funding basis points are displayed unchanged. Legacy rows without a basis-point snapshot display the recorded fee, without inventing a rate.

The comparison period is the last 30 days of funding dates, restricted to currently released payments. Actual net deducts their original commission and all successful subscription/renewal fees paid in that same environment and period. Hypothetical current-catalogue options each apply that option's commission per original payment, with per-payment rounding, and one full 30-day membership fee. Their difference is against the currently offered Free plan, not against an individual's historical contract. No qualifying gross means no savings table. A software trial never changes financial commission. No predicted bookings, guaranteed savings, lesson packs or real-money conversion are introduced.

The existing Free earnings statement also receives financial-environment filtering. Its PDF's simulation marking is preserved. A sandbox statement cannot prove real income.

## Validation

- Full backend suite: 412 passed, including seven PostgreSQL economics checks and two API checks (ten results including the suite parent).
- Full frontend suite: 243 passed, including delivery filtering, quote gains/losses and owner-specific cache invalidation.
- Native PostgreSQL plus actual React/browser walkthrough: 13 checks, zero browser exceptions. Includes R10,000 calculation, trial versus financial tier, refund-before-settlement, held-to-released transition, original commission history, owner/environment isolation, public/dashboard offers, reviewed checkout and cancellation, keyboard table/history and mobile overflow checks.
- Hosted rollback fixture: `tests/fixtures/tutor-economics-hosted-smoke.sql`, passed including Free statement generation. No synthetic accounts or money survived.
- Security advisors have the same four finding categories before/after; existing private RLS/no-policy, executable definer and password-protection findings remain separate work. Performance advisors reviewed. The added public RPC is security invoker.
- Frontend build and focused ESLint passed. Vite retains its existing large-chunk warning.

JOH-39 remains optional and unimplemented: tutor-specific four/eight lesson packs require separate funding and discount approval. This release neither advertises nor awards them.

# JOH-16: private personal learning

Eligible students can open My Learning → Start personal plan before booking tuition. The plan uses a compatible saved subject, curriculum and study phase, or a named tertiary module at the learner's saved institution. Creating a plan does not create lessons, payments or tutor access.

## Access and historical context

The authenticated owner is derived on the server. Profile completion, verified email, learning entitlement and existing guardian-authorisation checks still apply. Tutor, administrator and other student accounts do not gain access through plan creation. Personal plans cannot acquire tutor grants through legacy sharing actions; [JOH-18](personal-plan-tutor-linking.md) implements deliberate, scoped learner consent without changing earlier evidence provenance.

Each plan preserves curriculum, phase/grade, academic year, institution/programme and module context. Later profile edits do not rewrite those snapshots. Subject uniqueness is learner-wide; an existing personal subject plan is reused without relabelling its history. Module identity normalises the module code within the saved institution. Existing shared plans remain shared and cannot be converted implicitly.

## Goals, evidence and capacity

Students can set score, skill and practice goals, record results, observations and reflections, and complete their own practice. Every personal result is labelled self-recorded. Baselines and comparable follow-up results produce a usable personal chart without implying tutor review. Corrections preserve their previous values in history.

Self-completion is distinct from a verified achievement. Learners can pause, complete, archive and reopen personal goals; reopening checks capacity. Existing learner-wide plan and goal quotas apply, with atomic reservations for concurrent requests. No trial grants free tuition.

[JOH-19's canonical progress model](canonical-learning-progress.md) now supplies every calculation, chart and summary. Personal and tutor-reviewed series remain distinct; missing follow-up evidence is not zero progress, and practice targets are separate from academic achievements.

## Interfaces and UI updates

- `GET /workspace/learning/personal-options` returns the owner's saved compatible study options.
- `POST /workspace/learning/actions` accepts `startPersonalPlan` and the existing goal/evidence actions, enforcing personal permissions in SQL.
- Existing learning overview/detail reads return unshared private plans only to their eligible owner. An approved JOH-18 grant permits its named tutor to access that plan until expiry or withdrawal.
- Confirmed mutation responses update the affected owner's cached plan and list. Stale reads cannot overwrite a saved result, and the background does not reload during modal saves.

Shared learning still requires its existing counterpart agreement and review workflow. The interactive tutorial advances after actual saved actions, including personal plan creation, a goal and a reflection.

## Delivery and verification — 4 December 2026

Migration `20261204143634_personal_learning_plans.sql` is applied to the sandbox Supabase project. There are no new dependencies or environment variables. Deploy both updated application repositories to expose the new flow outside the workspace.

Verification: 244 backend tests and 191 frontend tests pass. The isolated browser flow used real PostgreSQL functions and backend controllers to start a software trial, create a plan and goal, record a reflection and comparable results, and finish the interactive tutorial. Desktop (1440px) and mobile (390px) had no overflow, page errors or document reloads during saves. Concurrent final-slot plan and goal requests reserved each slot once. No booking or billing event was created.

The hosted smoke test in `supabase/tests/personal_learning_plans.sql` runs in a transaction and rolls back all fixtures. It checked owner-only access, unverified evidence and preserved academic context; existing record counts and the plan fingerprint matched before and after. The migration added no security-advisor warnings.

The separate JOH-15 guardian procedure remains operator-review gated. This implementation does not enable that procedure or fabricate minor authorisation.

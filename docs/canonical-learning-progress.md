# JOH-19: canonical learning progress

The learning API returns one source-aware progress model for goal cards, student/tutor charts, summaries and reports. The frontend displays it without inferring achievement from raw records. Historical demo calculations and their demo writer have been removed from production code; calculation regression tests now exercise PostgreSQL and the real action API.

## Contract and evidence

Each goal's `result.modelVersion=1` includes its metric, evidence source, baseline/current marks, percentage-point change, target-gap progress, sample and qualifying counts, spacing requirements, chart and status. `scope` identifies the plan, goal, accepted goal revision and preserved education snapshot. Pending revisions do not change the current calculation. Changing an assessment category or established scope requires a new goal; accepted target revisions retain earlier versions and the original baseline.

| Measure | Meaning | Achievement |
| --- | --- | --- |
| Score | Comparable independent results within one goal; percentages normalised from original marks | Shared results require review/verification, required checks and spacing, the latest score meeting target, then explicit tutor confirmation |
| Skill | Independent demonstrations of the selected skill, with required spacing | Guided work and confidence alone cannot establish independent ability; shared achievement requires tutor confirmation |
| Practice | Completed activities against an agreed practice target | Displayed as practice completion, excluded from academic achievement totals |
| Confidence | A learner's reflection alongside evidence | Never converted into marks or assessed skill |

Personal goals accept self-recorded evidence only. Shared goals accept tutor-reviewed evidence, excluding self-recorded history even after tutor linking. Personal completion remains an explicit learner action and never becomes tutor verification. There is no cross-subject average or claim that a tutor caused a change.

## Score rules and incomplete states

For a 45% baseline, a 60% current mark and a 75% target, change is **+15 percentage points** and gap closure is **50%**: `(60−45)/(75−45)`. Chart, goal card and report use the same server result. Different maximum marks are normalised first; a stored cached percentage cannot override original marks.

- No suitable assessment: progress and change are null, with starting-evidence guidance.
- One baseline: its mark is visible, but improvement stays null until a comparable follow-up is recorded.
- Falling marks: signed change remains negative; the target-gap bar stops at zero.
- Baseline already meeting target: show target-review guidance, without a gap percentage or achievement inferred from that baseline.
- An explicit baseline that no longer qualifies: withhold its calculation and explain why it needs review. Do not silently choose a replacement.
- Legacy records without a baseline pointer: derive the earliest genuine qualifying baseline for reading, preserving all stored records.
- A full bar: indicates evidence progress, not tutor confirmation. Corrections recalculate every consumer and existing writers clear stale achievement confirmation when requirements cease to qualify.

Charts contain the baseline and latest 99 observations, explicitly labelled when truncated. Calculation/sample counts use the full series. Server summary totals for practice, review queues and personal skill observations also use all entries, rather than the capped visible lists. `progressSummary.modelVersion=1` separates academic achievements, self-completion and practice targets. Old or absent models produce an unavailable state rather than browser estimates or fake zeroes.

## Deployment and verification — 4 December 2026

Migration `20261204195831_canonical_learning_progress.sql` is applied to sandbox Supabase. It adds private helpers and an evidence-order index, replacing the existing read-model calculation paths. It does not rewrite saved evidence, goal versions, baselines or sharing grants. New helpers and the retained internal builder are not executable by browser roles. No dependency or environment-variable changes are required. Deploy the updated frontend to expose the new labels and projections outside the workspace.

`tests/canonical-learning-postgres.test.mjs` covers zero/one/two observations, zero and invalid baselines, legacy anchors, source isolation, different maximum marks, negative change, targets already met, accepted/pending revisions, corrected marks, required checks and spacing, all three metrics, confidence, immutable education context, truncated charts and full summary totals. Real writes reject invalid marks and scope changes and preserve target history. Frontend projection tests prohibit client-side inference from legacy payloads.

Final regression checks: 265 backend tests and 191 frontend tests pass, along with changed-file ESLint and the production build. The build still reports its existing large-chunk advisory. Removed frontend tests of the unused demo writer are replaced by actual SQL/API behaviour tests and projection-contract tests.

The native PostgreSQL/backend/browser walkthrough verifies the same 45→60/75 result across cards, chart and report, a keyboard-accessible chart-values table, personal/shared source boundaries and the existing agreement/consent flow. Desktop 1440px and mobile 390px have no horizontal overflow; modal saves cause zero document reloads and no page errors. Concurrent overview/detail/entitlement reads and writes, stale tutor switches and dark dashboard rendering pass.

`supabase/tests/canonical_learning_progress.sql` runs the real hosted personal and shared action flow, target confirmation and correction, then rolls back every fixture. Existing plans/goals/entries/versions/grants have matching before/after fingerprints; no fixture identities remain. Security-advisor findings are unchanged. This does not enable the separate guardian-procedure release gate.

[JOH-20 dashboard overviews](../../../Frontend/AeroGen-Tutoring/docs/learning-overview.md) now display contextual selected-plan/learner summaries and review/evidence prompts, with cached updates and account-switch/delayed-response checks. Core progress stays available on Free; advanced analysis/comparison stays behind JOH-30's existing server feature-readiness and tier checks.

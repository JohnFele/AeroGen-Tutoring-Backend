# JOH-7: Featured tutor selection policy

Date: 21 November 2026 (Africa/Johannesburg).
Status: Approved by John Fele on 21 November 2026. JOH-7 is complete as a policy decision. The package preview explains the policy; enforced selection/expiry remains JOH-31–34 and legacy reconciliation JOH-40.
Issue: [JOH-7](https://linear.app/johns-work/issue/JOH-7/approve-featured-selection-rubric-expiry-fairness-and-public-meaning).

## Meaning and eligibility

Featured is a free editorial selection by AeroGen, available equally to eligible Free, Pro, Premium and trial tutors. It is not purchased, promised with a subscription, an academic achievement, proof of statistically superior outcomes, or a guarantee of enquiries/bookings.

Require an approved tutor; cleared identity and required verification; a complete published profile with accurate subjects, curriculum, phases/grades, lesson formats and rates; genuinely bookable availability and acceptance of learners; essential platform, goal-setting and safeguarding training recorded through validated content-version completion; and no active safeguarding suspension or confirmed disqualifying conduct decision. An untriaged allegation alone must not automatically establish wrongdoing. Do not use payment tier, revenue or mere absence of reviews as selection criteria.

New tutors may qualify through reviewed subject/profile demonstrations, training and relevant availability before receiving any reviews. Top rated remains a separate evidence-based badge with its existing thresholds; one review never establishes Top rated. New and Top rated retain their separate lifecycle rules.

## Review and fairness

An admin or superuser records the eligibility evidence, reviewer, safe public reason, private decision notes, start/end timestamps and review date. No self-approval or approval of an account the reviewer controls; a personal/business conflict goes to an independent reviewer. No arbitrary is_featured write may bypass this record. Safe reasons are selected from a controlled vocabulary:

- Reviewed subject-profile demonstration.
- Curriculum-specific support.
- Local tutoring availability.
- Support for an underserved subject or area.

Public copy describes the selection, not undisclosed allegations, identity documents, a qualification not verified, or an invented learning outcome. Tie-break equally relevant nominations by oldest last-selected date (never-selected first), then request time, then stable ID. Monitor eligible exposure by curriculum/area without promising a quota of impressions or rotating unsuitable tutors into results.

## Duration, requests and removal

- Each selection lasts at most 30 days with exact server start/end timestamps. Expiry is enforced on reads, even if a reminder job stops. Renew only through a fresh eligibility review and audited decision; no automatic paid renewal.
- One open consideration/reconsideration request per tutor. New tutor-initiated requests have a 30-day cooldown after the last decision. Editing the same open request is allowed. Staff may nominate/review corrected eligibility sooner, recording why; this cannot bypass independent review or safety restrictions.
- Effective states: active, expired, suspended or revoked. Approval/identity/publication loss or a confirmed safeguarding restriction suspends eligibility immediately. Ordinary availability changes affect whether a tutor can be shown, without implying misconduct.
- Explain review outcomes privately and offer corrections/reconsideration. Membership downgrade/cancellation does not remove an otherwise valid editorial selection.

## Placement and examples

Keep the current gold Featured banner, its reserved width/space and existing layout. Featured takes banner precedence; otherwise Top rated, then New. Any other eligible labels sit underneath. Do not redesign these labels or add a generic Tutor Profile banner.

Apply approval, subject/curriculum/phase, lesson mode, price, chosen radius and exact-time availability filters before ranking. Preserve saved-tutor preference and nearby relevance. Within an eligible/relevance group: Featured plus Top rated, Featured, Top rated, then remaining tutors. A Featured tutor outside the chosen radius cannot override it. Homepage nearby tutors must be genuinely nearby and match the same eligibility checks.

- **Public explanation:** "Selected by AeroGen for curriculum-specific support. Reviewed 21 November 2026." Show expiry/review details through an accessible tap/keyboard explanation. This is not sponsored placement.
- **Admin example:** review a cleared Free tutor with a complete DBE Grades 10–12 Physical Sciences profile, validated essential training and open local availability. Record evidence and select for 21 November–21 December 2026 (at most 30 elapsed days). No reviews are required solely for Featured eligibility.
- **Featured + New:** gold Featured banner, New badge below; do not invent a rating or Top rated label.
- **Featured + Top rated:** gold Featured banner, Top rated below; precedence applies only within matching search results.

## Implementation tickets following approval

JOH-31 enforces eligibility, evidence, duration and expiry; JOH-32 replaces the raw toggle with the editorial workflow; JOH-33 adds consideration requests and feedback; JOH-34 applies matching/ranking and safe badge explanations. JOH-40 reconciles old Featured flags without claiming past eligibility was verified. These tickets need their own SQL/API/browser checks and rollout evidence. Policy approval and the informational package display do not create awards, change tutor status, or substitute for the enforcement work.

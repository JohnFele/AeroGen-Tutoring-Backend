// Public decision copy, not an entitlement engine. Commercial values come from
// the immutable database approval baseline; mutable drafts never feed this view.
const tiers = ['free', 'pro', 'premium'];
const studentBenefits = [
  ['Individual lesson requests, saved tutors and availability', 0],
  ['Basic progress, self-recorded results and shared tutor feedback', 0],
  ['Deeper subject and date trends', 1],
  ['Study checklists', 1],
  ['On-demand monthly progress PDF', 1],
  ['Weekly recurring lesson requests', 1],
  ['Daily and monthly recurring requests', 2],
  ['Exam planning and reminders', 2],
  ['Flexible reports and scheduled summaries', 2],
  ['Compatible subject and period comparisons', 2],
  ['Priority general support after safety/severity triage', 2],
];
const tutorBenefits = [
  ['Own rates, availability, students and booking tools', 0],
  ['Core learner goals, evidence review and feedback', 0],
  ['Essential platform, safety and goal-setting training', 0],
  ['Income statements, payouts and dispute support', 0],
  ['Pro training library and individual learner reports', 1],
  ['Monthly performance trends', 1],
  ['Weekly recurring lesson proposals', 1],
  ['Premium library, bulk preparation and scheduled reports', 2],
  ['Daily and monthly recurring proposals', 2],
  ['Priority general support after safety/severity triage', 2],
];

export function approvedMembershipPreview(baseline) {
  if (!baseline || !Array.isArray(baseline.packages) || baseline.packages.length !== 6) return null;
  const seen = new Set();
  const packages = baseline.packages.map(p => {
    if (!p || typeof p !== 'object') return null;
    const rank = tiers.indexOf(p.tier), audience = p.audience;
    if (rank < 0 || !['student', 'tutor'].includes(audience)
      || !Number.isSafeInteger(p.priceCents) || p.priceCents < 0 || (rank === 0) !== (p.priceCents === 0)
      || !Number.isSafeInteger(p.commissionBps) || p.commissionBps < 0 || p.commissionBps > 3000
      || audience === 'student' && p.commissionBps !== 0 || seen.has(`${audience}/${p.tier}`)) return null;
    seen.add(`${audience}/${p.tier}`);
    const limits = audience === 'student' ? { activePlans: [1, 5, 15][rank], activeGoals: [3, 20, 60][rank] }
      : { templates: [0, 10, 50][rank] };
    return {
      key: `${audience}-${p.tier}`, audience, tier: p.tier, name: ['Free', 'Pro', 'Premium'][rank],
      priceCents: p.priceCents, commissionBps: p.commissionBps, lessonCredits: 0, limits,
      features: (audience === 'student' ? studentBenefits : tutorBenefits)
        .map(([text, minimum]) => ({ text, included: rank >= minimum })),
    };
  });
  if (packages.some(p => !p)) return null;
  return {
    version: baseline.version, status: 'approved_upcoming', purchaseEnabled: false,
    packages, trial: { days: 30, cardRequired: false, automaticCharge: false, lessonCredits: 0, tutorCommissionBps: 1500 },
    featured: { paid: false, maximumDays: 30, requestCooldownDays: 30, newTutorsEligible: true },
  };
}

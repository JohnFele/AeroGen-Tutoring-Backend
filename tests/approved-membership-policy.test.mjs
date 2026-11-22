import { test } from 'node:test';
import assert from 'node:assert/strict';
import { approvedMembershipPreview } from '../src/utils/approvedMembershipPolicy.js';
import { createCatalogueHandlers } from '../src/controllers/membershipCatalogue.controller.js';

const baseline = () => ({ version: 2, packages: ['student', 'tutor'].flatMap(audience => ['free', 'pro', 'premium'].map((tier, i) => ({
  audience, tier, priceCents: (audience === 'student' ? [0, 7900, 14900] : [0, 14900, 29900])[i],
  commissionBps: audience === 'student' ? 0 : [1500, 1200, 1000][i],
}))) });

test('approved packages show learner-wide capacities and independent tutor preparation limits', () => {
  const preview = approvedMembershipPreview(baseline());
  assert.equal(preview.purchaseEnabled, false);
  assert.equal(preview.status, 'approved_upcoming');
  assert.deepEqual(preview.packages.filter(p => p.audience === 'student').map(p => p.limits), [
    { activePlans: 1, activeGoals: 3 }, { activePlans: 5, activeGoals: 20 }, { activePlans: 15, activeGoals: 60 },
  ]);
  assert.deepEqual(preview.packages.filter(p => p.audience === 'tutor').map(p => p.limits.templates), [0, 10, 50]);
  assert.ok(preview.packages.every(p => p.lessonCredits === 0));
  assert.equal(preview.trial.tutorCommissionBps, 1500);
  assert.equal(preview.featured.paid, false);
});
test('database prices are displayed without a frontend price fallback or private-field propagation', () => {
  const data = baseline(); data.packages[1].priceCents = 8800; data.proposer = 'private';
  assert.equal(approvedMembershipPreview(data).packages[1].priceCents, 8800);
  assert.equal(JSON.stringify(approvedMembershipPreview(data)).includes('private'), false);
  assert.equal(approvedMembershipPreview(undefined), null);
  data.packages[1].priceCents = -1; assert.equal(approvedMembershipPreview(data), null);
});
test('invalid/missing/duplicate tiers fail closed and no plan receives another tier’s features', () => {
  const data = baseline(); data.packages[0].tier = 'pro'; assert.equal(approvedMembershipPreview(data), null);
  assert.equal(approvedMembershipPreview({ packages: [] }), null);
  const preview = approvedMembershipPreview(baseline());
  assert.equal(preview.packages[0].features.find(f => f.text.includes('Exam planning')).included, false);
  assert.equal(preview.packages[2].features.find(f => f.text.includes('Exam planning')).included, true);
});
test('public catalogue extends the response without changing the offered plans or exposing raw snapshots', async () => {
  const offered = [{ id: 'existing-contract', price_cents: 179900 }];
  const handlers = createCatalogueHandlers({ publicClient: () => ({ rpc: () => ({ abortSignal: async () => ({ data: { plans: offered, approvedBaseline: baseline() } }) }) }) });
  let response; const res = { set() {}, json(value) { response = value; } };
  await handlers.publicRead({}, res, error => { throw error; });
  assert.deepEqual(response.plans, offered);
  assert.equal(response.approvedPreview.purchaseEnabled, false);
  assert.equal(response.approvedBaseline, undefined);
});

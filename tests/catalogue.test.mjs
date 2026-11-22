import { test } from 'node:test';
import assert from 'node:assert/strict';
import { validateCatalogue } from '../src/utils/membershipCatalogue.js';

const entry = audience => ({ key: `${audience}-free`, audience, tier: 'free', name: 'Free', description: 'Core account tools', priceCents: 0, lessonCredits: 0, commissionBps: audience === 'tutor' ? 1500 : 0, features: [{ text: 'Booking and support', included: true }], limits: {} });
const draft = () => ({ name: 'Reviewed release', reason: 'Update published membership terms', requiredApprovals: 2, model: 'legacy', packages: [entry('student'), entry('tutor')] });
test('catalogues require two or three independent reviewers and bounded integer money', () => {
  assert.equal(validateCatalogue(draft()).requiredApprovals, 2);
  assert.equal(validateCatalogue({ ...draft(), requiredApprovals: 3 }).requiredApprovals, 3);
  for (const requiredApprovals of [0, 1, 4, '2']) assert.throws(() => validateCatalogue({ ...draft(), requiredApprovals }));
  for (const priceCents of [-1, 0.1, '0', Infinity]) {
    const input = draft(); input.packages[0].priceCents = priceCents; assert.throws(() => validateCatalogue(input));
  }
});
test('catalogues retain one free plan per audience and reject duplicate or unsafe keys', () => {
  const input = draft(); input.packages.push(entry('student')); assert.throws(() => validateCatalogue(input));
  for (const key of ['<script>', 'student/free', 'a'.repeat(45)]) { const input = draft(); input.packages[0].key = key; assert.throws(() => validateCatalogue(input)); }
  assert.throws(() => validateCatalogue({ ...draft(), packages: [entry('student')] }));
});
test('untrusted feature descriptions cannot masquerade as arbitrary entitlement settings', () => {
  const input = draft(); input.packages[0].limits = { role: 'superUser' }; assert.throws(() => validateCatalogue(input));
  input.packages[0].limits = { activePlans: 5, activeGoals: 20 }; assert.deepEqual(validateCatalogue(input).packages[0].limits, input.packages[0].limits);
  input.packages[0].features[0].included = 'true'; assert.throws(() => validateCatalogue(input));
});
test('software memberships never create tuition credits and student plans never charge tutor commission', () => {
  const input = { ...draft(), model: 'software' }; input.packages[0].lessonCredits = 1; assert.throws(() => validateCatalogue(input));
  input.packages[0].lessonCredits = 0; input.packages[0].commissionBps = 100; assert.throws(() => validateCatalogue(input));
  input.packages[0].commissionBps = 0; assert.equal(validateCatalogue(input).model, 'software');
});

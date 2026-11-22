const object = value => value && typeof value === 'object' && !Array.isArray(value);
const integer = (value, max) => Number.isSafeInteger(value) && value >= 0 && value <= max;
const text = (value, min, max) => typeof value === 'string' && value.trim().length >= min && value.length <= max && !/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/.test(value);
const allowedLimits = ['activePlans', 'activeGoals', 'templates'];
export function validateCatalogue(value) {
  const fail = message => { throw new Error(message); };
  if (!object(value) || Object.keys(value).some(key => !['name','reason','requiredApprovals','model','packages'].includes(key))) fail('Send only the catalogue fields.');
  if (!text(value.name, 4, 100) || !text(value.reason, 10, 2000)) fail('Enter a release name (4–100 characters) and a reason (10–2,000 characters).');
  if (![2,3].includes(value.requiredApprovals)) fail('Require two or three independent approvals.');
  if (!['legacy','software'].includes(value.model)) fail('Choose a supported membership model.');
  if (!Array.isArray(value.packages) || value.packages.length < 2 || value.packages.length > 20) fail('Include between two and twenty packages.');
  const keys = new Set();
  for (const p of value.packages) {
    if (!object(p) || Object.keys(p).some(key => !['key','audience','tier','name','description','priceCents','lessonCredits','commissionBps','features','limits'].includes(key))) fail('Send only the supported package fields.');
    if (typeof p.key !== 'string' || !/^[a-z][a-z0-9-]{1,39}$/.test(p.key) || keys.has(p.key)) fail('Give each package a unique key of 2–40 lowercase letters, digits or hyphens.');
    keys.add(p.key);
    if (!['student','tutor'].includes(p.audience) || !['free','pro','premium'].includes(p.tier)) fail('Choose a package audience and tier.');
    if (!text(p.name, 2, 80) || !text(p.description, 5, 400)) fail('Enter a package name (2–80 characters) and description (5–400 characters).');
    if (!integer(p.priceCents, 10000000) || !integer(p.lessonCredits, 1000) || !integer(p.commissionBps, 3000)) fail('Use whole cents, 0–1,000 credits and commission between 0% and 30%.');
    if ((p.tier === 'free') !== (p.priceCents === 0)) fail('Free packages must cost zero; other tiers must have a positive price.');
    if (p.audience === 'student' && p.commissionBps !== 0 || (p.audience === 'tutor' || p.tier === 'free' || value.model === 'software') && p.lessonCredits !== 0) fail('Free and software plans cannot grant lesson credits; commission applies only to tutors.');
    if (!Array.isArray(p.features) || p.features.length > 20 || p.features.some(f => !object(f) || Object.keys(f).some(k => !['text','included'].includes(k)) || !text(f.text, 2, 180) || typeof f.included !== 'boolean')) fail('Use up to twenty benefits, each with text and an included flag.');
    if (!object(p.limits) || Object.entries(p.limits).some(([key, limit]) => !allowedLimits.includes(key) || !integer(limit, 10000))) fail('Use supported nonnegative plan, goal and template limits.');
  }
  for (const audience of ['student','tutor']) if (value.packages.filter(p => p.audience === audience && p.tier === 'free').length !== 1) fail('Keep exactly one free package for students and one for tutors.');
  return structuredClone(value);
}

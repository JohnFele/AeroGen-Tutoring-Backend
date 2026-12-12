const codes = new Set(['FEATURE_TIER_REQUIRED','FEATURE_NOT_READY','FEATURE_ROLE_REQUIRED','FEATURE_LIMIT_REACHED',
  'PROFILE_REQUIRED','EMAIL_VERIFICATION_REQUIRED','TUTOR_APPROVAL_REQUIRED','LEARNING_READINESS_REQUIRED',
  'TRIAL_ALREADY_USED','TRIAL_PAID_MEMBERSHIP','TRIAL_UNAVAILABLE']);

export function entitlementError(error) {
  if (error?.code !== '42501') return null;
  try {
    const data = JSON.parse(error.details ?? error.detail ?? 'null');
    if (data?.kind !== 'entitlement' || !codes.has(data.code)) return null;
    const body = { code: data.code, message: error.message || 'This feature is unavailable.' };
    for (const key of ['feature','ownerId','requiredTier','currentTier','readiness','limitKey','limit','used','requested','version','validUntil','releaseStage'])
      if (Object.hasOwn(data,key)) body[key]=data[key];
    return { status: 403, body };
  } catch { return null; }
}

export function sendEntitlementError(error,res) {
  const result = entitlementError(error);
  if (!result) return false;
  res.set('Cache-Control','private, no-store');
  res.status(result.status).json(result.body);
  return true;
}

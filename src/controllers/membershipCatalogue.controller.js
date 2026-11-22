import { createPublicSupabaseClient } from '../config/supabase.js';
import { validateCatalogue } from '../utils/membershipCatalogue.js';
import { approvedMembershipPreview } from '../utils/approvedMembershipPolicy.js';

const uuid = value => typeof value === 'string' && /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value);
export function createCatalogueHandlers({ publicClient = createPublicSupabaseClient } = {}) {
  const call = async (req, res, next, name, args, publicRead = false) => {
    try {
      const { data, error } = await (publicRead ? publicClient() : req.supabase).rpc(name, args).abortSignal(AbortSignal.timeout(15000));
      if (error) {
        const status = { '42501': 403, '22023': 400, '22P02': 400, PT404: 404, PT409: 409, PGRST202: 503, '42P01': 503 }[error.code];
        if (!status) return next(error);
        return res.status(status).json({ message: status === 503 ? 'Membership catalogue is waiting for its database migration.' : error.message });
      }
      res.set('Cache-Control', 'no-store');
      if (publicRead) {
        const { approvedBaseline, ...catalogue } = data || {};
        return res.json({ ...catalogue, approvedPreview: approvedMembershipPreview(approvedBaseline) });
      }
      return res.json(data);
    } catch (error) { return next(error); }
  };
  const list = (req, res, next) => {
    const page = Number(req.query.page || 1);
    if (!Number.isSafeInteger(page) || page < 1 || page > 10000) return res.status(400).json({ message: 'Choose a valid page.' });
    return call(req, res, next, 'admin_membership_catalogues', { _page: page });
  };
  const save = (req, res, next) => {
    try {
      const payload = validateCatalogue(req.body?.catalogue);
      if (req.body.requestId !== undefined && !uuid(req.body.requestId)) throw new Error('Use a valid draft request reference.');
      if (req.params.id && (!uuid(req.params.id) || !Number.isSafeInteger(req.body.revision) || req.body.revision < 1)) throw new Error('Reload this draft before saving.');
      return call(req, res, next, 'save_membership_catalogue', { _id: req.params.id || null, _revision: req.body.revision || null, _payload: payload, _request: req.body.requestId || null });
    } catch (error) { return res.status(400).json({ message: error.message }); }
  };
  const review = (req, res, next) => {
    const { revision, action, reason } = req.body || {};
    if (!uuid(req.params.id) || !Number.isSafeInteger(revision) || revision < 1 || !['submit','approve','reject'].includes(action)
      || action !== 'submit' && (typeof reason !== 'string' || reason.trim().length < 10 || reason.length > 2000)) return res.status(400).json({ message: 'Choose an action, reviewed revision and clear review notes.' });
    return call(req, res, next, 'review_membership_catalogue', { _id: req.params.id, _revision: revision, _action: action, _reason: reason || '' });
  };
  return { list, save, review, publicRead: (req, res, next) => call(req, res, next, 'public_membership_catalogue', {}, true) };
}
export const { list: listCatalogues, save: saveCatalogue, review: reviewCatalogue, publicRead: publicCatalogue } = createCatalogueHandlers();

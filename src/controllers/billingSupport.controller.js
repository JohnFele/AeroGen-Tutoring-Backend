import { isBookingSchemaUnavailable } from '../utils/bookingSchema.js';
import { screenshotArgs, triageArgs } from '../utils/bugReports.js';

const uuid = value => typeof value === 'string' && /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(value);
const text = (value, min, max) => typeof value === 'string' && value.trim().length >= min && value.length <= max;
const invalid = res => res.status(400).json({ message: 'Check the supplied details and try again.' });

function route(name, validate, format = data => data) {
  return async (req, res, next) => {
    const args = validate(req.body || {}, req.params, req.query);
    if (args === null) return invalid(res);
    try {
      const { data, error } = await req.supabase.rpc(name, args).abortSignal(AbortSignal.timeout(15000));
      if (error) {
        if (isBookingSchemaUnavailable(error)) return res.status(503).json({ message: 'Billing and ticketing are waiting for the database migration.' });
        const status = { '42501': 403, '22023': 400, PT404: 404, PT409: 409, PT429: 429, PT503: 503 }[error.code];
        return status ? res.status(status).json({ message: error.message }) : next(error);
      }
      res.set('Cache-Control', 'no-store');
      return res.json(format(data));
    } catch (error) { return next(error); }
  };
}

// Payment outcomes, provider identities and environments never come from a client.
const paymentRequest = (body, fields) => uuid(body.requestId) && Object.keys(body).every(key => fields.includes(key));
const paymentArgs = body => ({ _succeeds: true, _request: body.requestId }); // Legacy RPC argument; ignored by the server adapter.
const displayTicketReference = ({ case_reference, category_reference, ...ticket }) => ({ ...ticket, reference: case_reference || category_reference || ticket.reference });
export const billingOverview = route('my_account_billing', () => ({}));
export const tutorEconomics = route('my_tutor_commission_economics', () => ({}));
const statementDate = value => typeof value === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(value)
  && Number(value.slice(0,4)) > 0 && Number.isFinite(Date.parse(value)) && new Date(value).toISOString().slice(0,10) === value;
export const earningsStatement = route('my_tutor_earnings_statement', (_body, _params, query) =>
  statementDate(query.from) && statementDate(query.to) ? { _from: query.from, _to: query.to } : null);
export const changePlan = route('change_membership', body => paymentRequest(body,['plan','requestId']) && text(body.plan, 2, 30)
  ? { _plan: body.plan, ...paymentArgs(body) } : null);
const cents = value => Number.isSafeInteger(value) && value >= 0 && value <= 2147483647;
export const subscriptionQuote = route('quote_my_subscription_change', body => Object.keys(body).every(key=>key==='plan')
  && (body.plan===undefined||text(body.plan,2,30)) ? {_plan:body.plan??null} : null);
export const readSubscriptionQuote = route('my_subscription_quote', (_body,params) => uuid(params.id)?{_id:params.id}:null);
export const confirmPlan = route('confirm_subscription_quote', body => paymentRequest(body,['quoteId','requestId'])&&uuid(body.quoteId)
  ? {_quote:body.quoteId,_request:body.requestId}:null);
export const subscriptionReceipt = route('my_subscription_receipt', (_body, params) => uuid(params.id) ? { _receipt: params.id } : null);
export const lessonQuote = route('quote_my_lesson_checkout', (body, params) => uuid(params.id)&&Object.keys(body).every(key=>key==='source')&&['checkout','package'].includes(body.source)
  ? {_booking:params.id,_source:body.source}:null);
export const checkoutLesson = route('confirm_lesson_checkout', (body, params) => uuid(params.id) && paymentRequest(body,['quoteId','requestId']) && uuid(body.quoteId)
  ? { _booking: params.id, _quote:body.quoteId, _request:body.requestId } : null);
export const tutorPayout = route('request_payout', body => paymentRequest(body,['cents','requestId']) && cents(body.cents) && body.cents >= 10000
  ? { _cents: body.cents, _request: body.requestId } : null);
export const myPayouts = route('my_payouts', () => ({}));
export const refreshPayout = route('refresh_payout', (body,params) => uuid(params.id) && Object.keys(body).length===0 ? {_id:params.id} : null);
export const lessonOutcome = route('confirm_lesson_outcome', (body, params) => uuid(params.id) && typeof body.happened === 'boolean'
  && text(body.reason || '', body.happened ? 0 : 10, 2000)
  ? { _booking: params.id, _happened: body.happened, _reason: body.reason || '' } : null, status => ({ status }));
export const lessonRating = route('rate_completed_lesson', (body, params) => uuid(params.id)
  && Number.isInteger(body.rating) && body.rating >= 1 && body.rating <= 5
  ? { _booking: params.id, _rating: body.rating } : null);
export const myTickets = route('my_support_tickets', (_body, _params, query) => {
  const page = Number(query.page ?? 1);
  return Number.isSafeInteger(page) && page >= 1 && page <= 10000 ? { _offset: (page - 1) * 25 } : null;
}, tickets => ({ tickets: tickets.map(displayTicketReference) }));
export const newTicket = route('create_detailed_support_ticket', body => uuid(body.requestId) && ['billing','technical','account','other','bug'].includes(body.category)
  && (body.issue === undefined || text(body.issue,2,30)) && text(body.subject,4,120) && text(body.description,20,2000)
  ? { _request: body.requestId, _category: body.category, _issue: body.issue ?? null, _subject: body.subject, _description: body.description } : null, displayTicketReference);
export const newMemberBugReport = route('submit_member_bug_report', body => {
  const screenshot = screenshotArgs(body.screenshot);
  return screenshot && uuid(body.requestId) && text(body.subject,4,120) && text(body.description,20,2000)
    ? { _id: body.requestId, _subject: body.subject, _description: body.description, ...screenshot } : null;
}, displayTicketReference);
export const triageTicket = route('triage_member_ticket', (body, params) => {
  const args = triageArgs(body, body.version);
  return args && uuid(params.id) ? { _ticket: params.id, ...args } : null;
}, () => ({ saved: true }));
const ticketArgs = (_body, params) => uuid(params.id) ? { _ticket: params.id } : null;
export const myTicket = route('my_support_ticket', ticketArgs, ticket => ({ ticket: displayTicketReference(ticket) }));
export const resolveTicket = route('resolve_support_ticket', ticketArgs, () => ({ status: 'resolved' }));
export const adminTicket = route('admin_support_ticket', ticketArgs, ticket => ({ ticket: displayTicketReference(ticket) }));
export const adminSupportProgress = route('my_admin_support_progress', () => ({}));
export const adminSupportCheckIn = route('admin_support_check_in', () => ({}));
export const rateTicketReply = route('rate_support_reply', (body, params) => uuid(params.id) && uuid(params.replyId)
  && Number.isInteger(body.score) && body.score >= 1 && body.score <= 5
  ? { _ticket: params.id, _reply: params.replyId, _score: body.score } : null, () => ({ saved: true }));
export const replyTicket = route('reply_support_ticket', (body, params) => uuid(params.id) && uuid(body.requestId) && text(body.message,2,2000)
  ? { _ticket: params.id, _body: body.message, _request: body.requestId } : null, () => ({ saved: true }));
export const updateTicket = route('update_support_ticket', (body, params) => uuid(params.id) && Number.isSafeInteger(body.version)
  && body.version > 0 && ['investigating','waiting','resolved'].includes(body.status) && text(body.reply || '',0,2000)
  && text(body.outcome || '',0,2000) && [undefined,'','release','refund','happened','not_happened'].includes(body.settlement)
  ? { _ticket: params.id, _version: body.version, _status: body.status, _reply: body.reply || '', _outcome: body.outcome || '', _settlement: body.settlement || null } : null,
() => ({ saved: true }));

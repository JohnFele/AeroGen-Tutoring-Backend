import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { PGlite } from '@electric-sql/pglite';

test('approved software packages are real sandbox offers with preserved legacy contracts', async t => {
  const db = new PGlite();
  try {
    for (const file of ['tests/fixtures/catalogue-base.sql', 'supabase/migrations/20261121190421_membership_catalogue_governance.sql', 'supabase/migrations/20261121205047_approved_membership_preview.sql']) {
      await db.exec(await readFile(new URL('../' + file, import.meta.url), 'utf8'));
    }
    const ids = Array.from({ length: 5 }, (_, i) => 'a7300000-0000-4000-8000-' + String(i + 1).padStart(12, '0'));
    for (const [i, id] of ids.entries()) await db.query("insert into public.profiles values($1,'Test','Account',$2)", [id, i < 3 ? 'admin' : 'student']);
    await db.query("insert into private.memberships(owner,plan_id,period_start,period_end) values($1,'learning',now(),now()+interval '20 days')", [ids[3]]);
    await db.query("insert into private.billing_events(owner,kind,target,amount_cents,status,lesson_credits_awarded) values($1,'subscription','learning',179900,'succeeded',8)", [ids[3]]);
    const before = (await db.query('select * from private.memberships where owner=$1', [ids[3]])).rows[0];
    await db.exec(await readFile(new URL('../supabase/migrations/20261122044148_activate_software_membership_sandbox.sql', import.meta.url), 'utf8'));
    const receipts = await readFile(new URL('../supabase/migrations/20261105125039_subscription_checkout_receipts.sql', import.meta.url), 'utf8');
    // The minimal ledger fixture already includes this original migration's column.
    await db.exec(receipts.replace('alter table private.billing_events add column subscription_details jsonb;', ''));
    const value = async (sql, args = []) => (await db.query(sql, args)).rows[0].value;
    const as = async id => db.query("select set_config('request.jwt.claim.sub',$1,false),set_config('request.jwt.claims','{\"aal\":\"aal2\"}',false)", [id]);
    const catalogue = await value('select public.public_membership_catalogue() value');
    const pro = catalogue.plans.find(p => p.package_key === 'student-pro');
    const premium = catalogue.plans.find(p => p.package_key === 'student-premium');

    await t.test('public cards have six versioned billable identifiers and the approved actual prices', async () => {
      assert.equal(catalogue.model, 'software'); assert.equal(catalogue.checkoutMode, 'sandbox');
      assert.equal(catalogue.plans.length, 6); assert.equal(catalogue.approvedBaseline, null);
      assert.deepEqual(catalogue.plans.filter(p => p.audience === 'student').map(p => p.price_cents), [0, 7900, 14900]);
      assert.deepEqual(catalogue.plans.filter(p => p.audience === 'tutor').map(p => p.fee_bps), [1500, 1200, 1000]);
      assert.ok(catalogue.plans.every(p => p.lesson_credits === 0 && p.id.includes('-v')));
      assert.deepEqual(premium.limits, { activePlans: 15, activeGoals: 60 });
      assert.deepEqual((await db.query('select * from private.memberships where owner=$1', [ids[3]])).rows[0], before);
      assert.equal(await value("select price_cents value from private.billing_plans where id='learning'"), 179900);
    });
    await t.test('old paid terms, existing credits and current/scheduled actions remain available', async () => {
      await as(ids[3]); const billing = await value('select public.my_account_billing() value');
      assert.equal(billing.membership.plan_id, 'learning');
      assert.equal(billing.plans.find(p => p.id === 'learning').offered, false);
      assert.equal(billing.plans.filter(p => p.offered).length, 3);
      assert.equal(await value('select sum(lesson_credits_awarded)::int value from private.billing_events where owner=$1', [ids[3]]), 8);
      const result = await value('select public.change_membership($1,true,gen_random_uuid()) value', [pro.id]);
      assert.equal(result.status, 'scheduled'); assert.equal(result.amount_cents, 0);
    });
    await t.test('checkout validates exact quotes; failed simulation grants nothing, success activates without credits', async () => {
      await as(ids[4]); let billing = await value('select public.my_account_billing() value');
      const confirm = (amount, success) => value('select public.confirm_membership_change($1,$2,gen_random_uuid(),$3,$4,null,null,$5,$5) value', [pro.id, success, ids[4], billing.membership.plan_id, amount]);
      await assert.rejects(confirm(1, true), /price changed/);
      const failed = await confirm(7900, false); assert.equal(failed.status, 'failed');
      assert.equal((await value('select public.my_account_billing() value')).membership.plan_id, billing.membership.plan_id);
      const success = await confirm(7900, true); assert.equal(success.status, 'succeeded'); assert.equal(success.amount_cents, 7900);
      billing = await value('select public.my_account_billing() value'); assert.equal(billing.membership.plan_id, pro.id);
      assert.equal(await value('select sum(lesson_credits_awarded)::int value from private.billing_events where owner=$1', [ids[4]]), 0);
    });
    await t.test('future software price edits still require independent exact-revision approvals', async () => {
      await as(ids[0]); const active = await value('select private.admin_membership_catalogues(1)->\'active\' value');
      const payload = { ...active.payload, name: 'Reviewed sandbox price change', reason: 'Test a future software package price change', packages: active.payload.packages.map(p => p.key === 'student-pro' ? { ...p, priceCents: 8800 } : p) };
      const draft = await value('select public.save_membership_catalogue(null,null,$1) value', [payload]);
      const review = action => value("select public.review_membership_catalogue($1,$2,$3,'Reviewed exact prices and limits') value", [draft.id, draft.revision, action]);
      await review('submit'); await assert.rejects(review('approve'), /proposer/);
      await as(ids[1]); assert.equal((await review('approve')).status, 'pending');
      assert.equal((await value('select public.public_membership_catalogue() value')).version, catalogue.version);
      await as(ids[2]); assert.equal((await review('approve')).status, 'published');
      assert.equal((await value('select public.public_membership_catalogue() value')).plans.find(p => p.package_key === 'student-pro').price_cents, 8800);
      assert.equal(await value('select price_cents value from private.billing_plans where id=$1', [pro.id]), 7900);
    });
    await t.test('disabled mode blocks software publication and new software purchases', async () => {
      await db.exec("update private.membership_catalogue_current set software_checkout_mode='disabled'");
      await as(ids[0]); const active = await value('select private.admin_membership_catalogues(1)->\'active\' value');
      const draft = await value('select public.save_membership_catalogue(null,null,$1) value', [active.payload]);
      await value("select public.review_membership_catalogue($1,$2,'submit','') value", [draft.id, draft.revision]);
      await as(ids[1]); await assert.rejects(value("select public.review_membership_catalogue($1,$2,'approve','Reviewed software release') value", [draft.id, draft.revision]), { code: 'PT409' });
      await as(ids[4]); await assert.rejects(value('select public.change_membership($1,true,gen_random_uuid()) value', [premium.id]), { code: 'PT409' });
    });
  } finally { await db.close(); }
});

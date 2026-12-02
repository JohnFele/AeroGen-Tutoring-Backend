import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { PGlite } from '@electric-sql/pglite';

const migration = '../supabase/migrations/20261202105301_owner_scoped_entitlements.sql';
const id = n => `a9200000-0000-4000-8000-${String(n).padStart(12, '0')}`;
test('JOH-9 uses server-owned memberships, owner scope and exact expiry', async t => {
  const db = new PGlite();
  const value = async (sql, args = []) => (await db.query(sql, args)).rows[0].value;
  const as = async (owner, role = 'authenticated') => {
    await db.exec('reset role');
    await db.query("select set_config('request.jwt.claim.sub',$1,false),set_config('request.jwt.claims',$2,false)", [owner || '', JSON.stringify({ role, aal: 'aal2', user_metadata: { tier: 'premium' } })]);
    await db.exec(`set role ${role}`);
  };
  try {
    await db.exec(await readFile(new URL('./fixtures/catalogue-base.sql', import.meta.url), 'utf8'));
    for (const file of ['20261121190421_membership_catalogue_governance.sql', '20261121205047_approved_membership_preview.sql', '20261122044148_activate_software_membership_sandbox.sql'])
      await db.exec(await readFile(new URL('../supabase/migrations/' + file, import.meta.url), 'utf8'));
    await db.exec(await readFile(new URL('./fixtures/entitlements-base.sql', import.meta.url), 'utf8'));
    await db.exec(await readFile(new URL('../supabase/migrations/20261118070323_managed_tutor_resource_library.sql', import.meta.url), 'utf8'));
    await db.exec(await readFile(new URL(migration, import.meta.url), 'utf8'));
    for (let n = 1; n <= 8; n++) await db.query("insert into public.profiles(id,first_name,last_name,role) values($1,'Test','Account',$2)", [id(n), n <= 4 ? 'student' : n === 8 ? 'admin' : 'tutor']);
    await db.query('insert into public.tutor_profiles(user_id,is_approved) values($1,true),($2,true),($3,false)', [id(5), id(6), id(7)]);
    await db.query("insert into private.learner_age_profiles(student_id,birth_date) values($1,'2000-01-01'),($2,'2000-01-01'),($3,'2000-01-01'),($4,'2015-01-01')", [id(1), id(2), id(3), id(4)]);
    const plan = async (owner, tier) => {
      await db.exec('reset role');
      await db.query("insert into private.memberships(owner,plan_id,period_start,period_end) select $1,id,case when price_cents>0 then now() end,case when price_cents>0 then now()+interval '30 days' end from private.billing_plans where audience=(select role from public.profiles where id=$1) and tier=$2 and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton) on conflict(owner) do update set plan_id=excluded.plan_id,period_start=excluded.period_start,period_end=excluded.period_end", [owner, tier]);
    };
    await plan(id(2), 'pro'); await plan(id(3), 'premium'); await plan(id(5), 'premium');
    await t.test('Free ignores forged metadata, reports limits and cannot borrow a Premium tutor package', async () => {
      await as(id(1));
      const snapshot = await value('select public.my_feature_entitlements() value');
      assert.equal(snapshot.financial.tier, 'free'); assert.equal(snapshot.features.tier, 'free');
      assert.equal(snapshot.limits.activePlans, 1); assert.equal(snapshot.limits.activeGoals, 3);
      assert.equal(snapshot.quotaEnforcementReady, false);
      const denied = await value("select public.check_my_feature_access('booking.recurring.weekly',null) value");
      assert.equal(denied.allowed, false); assert.equal(denied.code, 'FEATURE_TIER_REQUIRED'); assert.equal(denied.requiredTier, 'pro');
      await assert.rejects(db.query('select public.my_feature_entitlements($1)', [id(5)]), /does not exist/);
    });
    await t.test('Pro and Premium differ; unfinished features remain unavailable rather than fabricated', async () => {
      await as(id(2));
      assert.equal((await value("select public.check_my_feature_access('booking.recurring.weekly',null) value")).allowed, true);
      assert.equal((await value("select public.check_my_feature_access('booking.recurring.daily',null) value")).allowed, false);
      await as(id(3));
      assert.equal((await value("select public.check_my_feature_access('booking.recurring.daily',null) value")).allowed, true);
      assert.equal((await value("select public.check_my_feature_access('learning.examPlanner',null) value")).code, 'FEATURE_NOT_READY');
    });
    await t.test('An expired paid period falls back without simulating renewal or changing financial records', async () => {
      await db.exec('reset role');
      await db.query("update private.memberships set period_end=now()-interval '1 second' where owner=$1", [id(3)]);
      const count = await value('select count(*) value from private.billing_events');
      await as(id(3));
      const snapshot = await value('select public.my_feature_entitlements() value');
      assert.equal(snapshot.financial.tier, 'free'); assert.equal(snapshot.financial.contractTier, 'premium'); assert.equal(snapshot.features.tier, 'free');
      await db.exec('reset role'); assert.equal(await value('select count(*) value from private.billing_events'), count);
      assert.ok(await value('select period_end<now() value from private.memberships where owner=$1', [id(3)]));
    });
    await t.test('A feature-only trial changes no price, commission or credit and expires without a worker', async () => {
      await db.exec('reset role');
      await db.query("insert into private.membership_feature_trials(owner,plan_id,starts_at,expires_at) select $1,id,now()-interval '1 day',now()+interval '29 days' from private.billing_plans where audience='tutor' and tier='premium' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)", [id(6)]);
      await as(id(6)); const active = await value('select public.my_feature_entitlements() value');
      assert.equal(active.financial.tier, 'free'); assert.equal(active.financial.commissionBps, 1500);
      assert.equal(active.features.tier, 'premium'); assert.equal(active.features.source, 'trial');
      await db.exec('reset role');
      await db.query("update private.membership_feature_trials set starts_at=now()-interval '30 days',expires_at=now() where owner=$1", [id(6)]);
      await as(id(6)); assert.equal((await value('select public.my_feature_entitlements() value')).features.tier, 'free');
    });
    await t.test('Profile, tutor approval and guardian readiness are independent from membership', async () => {
      await as(id(4)); assert.equal((await value("select public.check_my_feature_access('learning.core',null) value")).code, 'LEARNING_READINESS_REQUIRED');
      await as(id(7)); assert.equal((await value("select public.check_my_feature_access('tutor.resources.free',null) value")).code, 'TUTOR_APPROVAL_REQUIRED');
      await db.exec('reset role'); await db.query('update public.profiles set profile_setup_pending=true where id=$1', [id(2)]);
      await as(id(2)); assert.equal((await value("select public.check_my_feature_access('booking.recurring.weekly',null) value")).code, 'PROFILE_REQUIRED');
    });
    await t.test('Private records, anonymous access and worker impersonation are denied', async () => {
      await as(id(1));
      await assert.rejects(db.query('select * from private.membership_feature_trials'), /permission denied/);
      await assert.rejects(db.query("select public.feature_access_for_job($1,'booking.recurring.weekly',null)", [id(5)]), /permission denied/);
      await as(null, 'anon'); await assert.rejects(db.query('select public.my_feature_entitlements()'), /permission denied/);
    });
    await t.test('Learner-owned permissions cannot be borrowed from a tutor, another learner or an administrator', async () => {
      await db.exec('reset role');
      await db.query('insert into private.learning_plans(id,student_id) values($1,$2)', [id(20), id(1)]);
      await db.query("insert into private.learning_access values($1,$2,'active',now()+interval '1 day')", [id(20), id(5)]);
      await as(id(5));
      const scoped = await value("select public.check_my_feature_access('learning.analysis.subject',$1) value", [id(20)]);
      assert.equal(scoped.ownerId, id(1)); assert.equal(scoped.currentTier, 'free'); assert.equal(scoped.code, 'FEATURE_TIER_REQUIRED');
      assert.equal(Object.hasOwn(scoped, 'financial'), false);
      await as(id(2)); await assert.rejects(db.query("select public.check_my_feature_access('learning.core',$1)", [id(20)]), /unavailable/);
      await as(id(8)); await assert.rejects(db.query("select public.check_my_feature_access('learning.core',$1)", [id(20)]), /unavailable/);
      await as(id(1)); assert.equal((await value("select public.check_my_feature_access('learning.core',$1) value", [id(20)])).allowed, true);
      await db.exec('reset role'); await db.query("update private.learning_access set status='revoked' where plan_id=$1", [id(20)]);
      await as(id(5)); await assert.rejects(db.query('select public.my_learning_progress($1)', [id(20)]), /unavailable/);
      await db.exec('reset role'); await db.query("update private.learning_access set status='active',expires_at=now() where plan_id=$1", [id(20)]);
      await as(id(5)); await assert.rejects(db.query("select public.check_my_feature_access('learning.core',$1)", [id(20)]), /unavailable/);
    });
    await t.test('Guarded resources return metadata only when locked, and direct answer/save RPCs cannot bypass the tier', async () => {
      await as(id(6));
      let library = await value('select public.my_tutor_resource_library() value');
      const paid = library.resources.find(item => item.id === 'marketing-kit');
      assert.equal(paid.minimumTier, 'premium'); assert.equal(paid.locked, true); assert.deepEqual(paid.sections, []); assert.equal(paid.sourceUrl, null);
      assert.equal(library.resources.find(item => item.id === 'lesson-planning').locked, false);
      assert.deepEqual(library.courses.find(item => item.id === 'effective-lessons').lessons, []);
      await assert.rejects(db.query("select public.save_tutor_library_item('marketing-kit',true)"), error => JSON.parse(error.detail).code === 'FEATURE_TIER_REQUIRED');
      await assert.rejects(db.query("select public.answer_tutor_course_lesson('effective-lessons','clear-outcomes',0,1)"), /Pro is required/);
      await plan(id(6), 'pro'); await as(id(6)); library = await value('select public.my_tutor_resource_library() value');
      assert.equal(library.courses.find(item => item.id === 'effective-lessons').locked, false);
      assert.equal(library.resources.find(item => item.id === 'marketing-kit').locked, true);
      await as(id(5)); library = await value('select public.my_tutor_resource_library() value');
      assert.equal(library.resources.find(item => item.id === 'marketing-kit').locked, false);
      assert.ok(library.resources.find(item => item.id === 'marketing-kit').sections.length > 0);
    });
    await t.test('The database rejects new paid recurring series on Free, using the initiator rather than the recipient', async () => {
      // A minimal writer exposes the actual private-table trigger just as the existing series RPC does.
      await db.exec('reset role');
      await db.exec("create function public.test_series_write(_frequency text) returns uuid language plpgsql security definer set search_path='' as $$declare result uuid; begin insert into private.recurring_booking_requests(owner,request_id,payload) values(auth.uid(),gen_random_uuid(),jsonb_build_object('frequency',_frequency)) returning id into result; return result; end$$; grant execute on function public.test_series_write(text) to authenticated");
      await as(id(1)); await assert.rejects(db.query("select public.test_series_write('weekly')"), error => JSON.parse(error.detail).code === 'FEATURE_TIER_REQUIRED');
      await as(id(6)); assert.ok(await value("select public.test_series_write('weekly') value"));
      await assert.rejects(db.query("select public.test_series_write('monthly')"), /Premium is required/);
      await as(id(5)); assert.ok(await value("select public.test_series_write('daily') value"));
      await assert.rejects(db.query("select public.test_series_write('yearly')"), /valid repeat/);
    });
    await t.test('Worker checks revalidate the job owner, revoked consent and role rather than inheriting a service-wide Premium plan', async () => {
      await as(id(5), 'service_role');
      assert.equal((await value("select public.feature_access_for_job($1,'booking.recurring.weekly',null) value", [id(1)])).allowed, false);
      await assert.rejects(db.query("select public.feature_access_for_job($1,'learning.core',$2)", [id(5), id(20)]), /unavailable/);
      await as(id(1)); await assert.rejects(db.query('select private.feature_snapshot($1)', [id(5)]), /permission denied/);
    });
    await t.test('The private capacity contract returns a structured limit error and cannot be called with forged client usage', async () => {
      await db.exec('reset role');
      await assert.rejects(db.query("select private.assert_feature_capacity($1,'activeGoals',3,1)", [id(1)]), error => {
        const detail = JSON.parse(error.detail); return detail.code === 'FEATURE_LIMIT_REACHED' && detail.limit === 3 && detail.used === 3;
      });
      await as(id(1)); await assert.rejects(db.query("select private.assert_feature_capacity($1,'activeGoals',0,1)", [id(1)]), /permission denied/);
    });
    await t.test('Admin tier changes preserve essential training and require current versions', async () => {
      await as(id(8));
      const items = await value('select public.admin_tutor_library() value');
      const resource = items.find(item => item.id === 'marketing-kit');
      const editable = row => Object.fromEntries(['id','kind','title','description','category','format','minutes','status','minimum_tier','sections','lessons','source_url','supporting_resource_id'].map(key => [key,row[key]]));
      const changed = { ...editable(resource), minimum_tier: 'pro' };
      await db.query('select public.admin_save_tutor_library_item($1::jsonb,$2)', [JSON.stringify(changed), resource.version]);
      const updated = (await value('select public.admin_tutor_library() value')).find(item => item.id === resource.id);
      assert.equal(updated.minimum_tier, 'pro');
      await assert.rejects(db.query('select public.admin_save_tutor_library_item($1::jsonb,$2)', [JSON.stringify(changed), resource.version]), /changed|refresh|newer/i);
      const essential = items.find(item => item.id === 'lesson-planning');
      await assert.rejects(db.query('select public.admin_save_tutor_library_item($1::jsonb,$2)', [JSON.stringify({ ...editable(essential), minimum_tier: 'premium' }), essential.version]), /Essential training/);
    });
    await t.test('Legacy import skips locked items atomically and remains idempotent', async () => {
      await as(id(7));
      await db.exec('reset role'); await db.query('update public.tutor_profiles set is_approved=true where user_id=$1', [id(7)]); await as(id(7));
      await db.query('select public.import_tutor_library_progress($1,$2)', [['marketing-kit','lesson-planning'], ['clear-outcomes','baseline']]);
      let library = await value('select public.my_tutor_resource_library() value');
      assert.deepEqual(library.saved, ['lesson-planning']);
      assert.ok(library.completedLessons.every(key => !key.startsWith('effective-lessons:')));
      await db.query('select public.import_tutor_library_progress($1,$2)', [['session-agreement'], []]);
      library = await value('select public.my_tutor_resource_library() value');
      assert.deepEqual(library.saved, ['lesson-planning']);
    });
    await t.test('Future and revoked trials grant no access, and the account cannot start another trial', async () => {
      await db.exec('reset role');
      await db.query("delete from private.memberships where owner=$1", [id(6)]);
      await db.query("update private.membership_feature_trials set starts_at=now()+interval '1 day',expires_at=now()+interval '31 days' where owner=$1", [id(6)]);
      await as(id(6)); assert.equal((await value('select public.my_feature_entitlements() value')).features.tier, 'free');
      await db.exec('reset role');
      await db.query("update private.membership_feature_trials set starts_at=now()-interval '1 day',expires_at=now()+interval '29 days',revoked_at=now() where owner=$1", [id(6)]);
      await as(id(6)); assert.equal((await value('select public.my_feature_entitlements() value')).features.tier, 'free');
      await db.exec('reset role');
      await assert.rejects(db.query("insert into private.membership_feature_trials(owner,plan_id,starts_at,expires_at) select owner,plan_id,now(),now()+interval '30 days' from private.membership_feature_trials where owner=$1", [id(6)]), /duplicate key/);
      await as(id(6));
      assert.equal((await value("select public.check_my_feature_access('tutor.incomeStatement',null) value")).allowed, true);
      assert.equal((await value("select public.check_my_feature_access('account.receipts',null) value")).allowed, true);
    });
  } finally { await db.close(); }
});

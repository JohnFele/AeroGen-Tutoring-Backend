import test from 'node:test';import assert from 'node:assert/strict';import {PGlite} from '@electric-sql/pglite';
import {buildLessonDatabase} from './helpers/lessonDatabase.mjs';import {as,id,setPlan} from './helpers/learningDatabase.mjs';
test('Release access matrix: role, financial/software state and independent readiness',async t=>{
 const db=new PGlite(),value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 try{
  await buildLessonDatabase(db);
  const states=['free','pro','premium','trial','expired_trial','expired_paid'];
  for(const role of ['student','tutor'])for(const state of states){
   const actor=id(role==='student'?1:3),tier=['pro','premium','expired_paid'].includes(state)?state==='expired_paid'?'premium':state:'free';
   await setPlan(db,actor,tier);await db.query('delete from private.membership_feature_trials where owner=$1',[actor]);
   if(state==='expired_paid')await db.query("update private.memberships set period_start=now()-interval '40 days',period_end=now()-interval '9 days' where owner=$1",[actor]);
   if(state==='trial'||state==='expired_trial')await db.query("insert into private.membership_feature_trials(owner,plan_id,starts_at,expires_at) select $1,id,case when $2='trial' then now()-interval '1 day' else now()-interval '720 hours' end,case when $2='trial' then now()+interval '29 days' else now() end from private.billing_plans where audience=$3 and tier='premium' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)",[actor,state,role]);
   const financial=['expired_paid','trial','expired_trial'].includes(state)?'free':state,software=state==='trial'?'premium':financial;
   for(const condition of ['ready','profile_pending','unverified_email',role==='tutor'?'identity_correction':'minor_without_consent'])await t.test(`${role} / ${state} / ${condition}`,async()=>{
    await db.exec('reset role');await db.query('update public.profiles set profile_setup_pending=$2,is_verified=$3,identity_correction_required=$4 where id=$1',[actor,condition==='profile_pending',condition!=='unverified_email',condition==='identity_correction']);
    if(role==='student'){
     await db.query('delete from private.learning_clearances where student_id=$1',[actor]);await db.query("update private.learner_age_profiles set birth_date=case when $2 then date '2015-01-01' else date '2000-01-01' end where student_id=$1",[actor,condition==='minor_without_consent']);
     if(condition!=='minor_without_consent')await db.query("insert into private.learning_clearances(student_id,basis,recorded_by) values($1,'adult_declaration',$1)",[actor]);
    }
    await as(db,actor);await db.query("select set_config('request.jwt.claims',$1,false)",[JSON.stringify({role:'authenticated',aal:'aal2',user_metadata:{tier:'premium',role:'superUser',paymentSucceeded:true}})]);
    const snapshot=await value('select public.my_feature_entitlements() value');assert.equal(snapshot.ownerId,actor);assert.equal(snapshot.audience,role);assert.equal(snapshot.financial.tier,financial);assert.equal(snapshot.features.tier,state==='trial'&&condition!=='ready'?'free':software);
    const feature=role==='student'?'learning.core':'tutor.resources.free',decision=await value('select public.check_my_feature_access($1,null) value',[feature]);
    assert.equal(decision.allowed,condition==='ready');assert.equal(decision.ownerId,actor);
    if(condition==='profile_pending')assert.equal(decision.code,'PROFILE_REQUIRED');
    if(condition==='unverified_email')assert.equal(decision.code,'EMAIL_VERIFICATION_REQUIRED');
    if(condition==='minor_without_consent')assert.equal(decision.code,'LEARNING_READINESS_REQUIRED');
    if(condition==='identity_correction')assert.equal(decision.code,'TUTOR_APPROVAL_REQUIRED');
    if(condition==='ready'){
     const weekly=await value("select public.check_my_feature_access('booking.recurring.weekly',null) value"),daily=await value("select public.check_my_feature_access('booking.recurring.daily',null) value");
     assert.equal(weekly.allowed,['pro','premium'].includes(software));assert.equal(daily.allowed,software==='premium');
    }
    await assert.rejects(value('select public.my_feature_entitlements($1) value',[id(2)]),/does not exist/);
   });
   await db.exec('reset role');await db.query('update public.profiles set profile_setup_pending=false,is_verified=true,identity_correction_required=false where id=$1',[actor]);
  }
  await t.test('Read-only access checks mint no payment, outcome, credit or notification',async()=>{await db.exec('reset role');for(const table of ['private.billing_events','private.lesson_credit_lots','private.lesson_outcomes','public.notifications'])assert.equal(Number(await value(`select count(*) value from ${table}`)),0)});
 }finally{await db.close()}
});

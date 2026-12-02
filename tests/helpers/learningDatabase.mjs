import { readFile } from 'node:fs/promises';
export const baseMigrations = [
 '20261121190421_membership_catalogue_governance.sql', '20261121205047_approved_membership_preview.sql',
 '20261122044148_activate_software_membership_sandbox.sql',
];
export const featureMigrations = [
 '20261106170000_live_learning_progress.sql','20261106180000_learning_profile_and_tutorial.sql',
 '20261106180001_preserve_staff_learning_revocations.sql','20261118070323_managed_tutor_resource_library.sql',
 '20261202105301_owner_scoped_entitlements.sql',
];
export async function buildLearningDatabase(db, additions=[]) {
 const file = path => readFile(new URL('../'+path,import.meta.url),'utf8');
 let base = await file('fixtures/catalogue-base.sql');
 base=base.replace('create role anon; create role authenticated;',()=>"do $$begin create role anon;exception when duplicate_object then null;end$$; do $$begin create role authenticated;exception when duplicate_object then null;end$$;");
 base=base.replace('subject_id uuid','subject_id bigint').replace('public.subjects(id uuid','public.subjects(id bigint');
 await db.exec(base);
 for(const migration of baseMigrations)await db.exec(await file('../supabase/migrations/'+migration));
 await db.exec(await file('fixtures/learning-quota-base.sql'));
 for(const migration of [...featureMigrations,...additions])await db.exec(await file('../supabase/migrations/'+migration));
}
export const id = n => `a9300000-0000-4000-8000-${String(n).padStart(12,'0')}`;
export async function as(db,owner,role='authenticated'){
 await db.exec('reset role');
 await db.query("select set_config('request.jwt.claim.sub',$1,false),set_config('request.jwt.claims',$2,false)",[owner||'',JSON.stringify({role,aal:'aal2'})]);
 await db.exec(`set role ${role}`);
}
export async function seedLearner(db) {
 for(const [n,role] of [[1,'student'],[2,'student'],[3,'tutor'],[4,'tutor'],[5,'admin']]){
  await db.query("insert into public.profiles(id,first_name,last_name,role) values($1,'Test','Account',$2)",[id(n),role]);
  await db.query("insert into auth.users(id,email,email_confirmed_at) values($1,$2,now())",[id(n),`test-${n}@example.test`]);
 }
 await db.exec("insert into public.subjects(id,name) values(1,'Mathematics'),(2,'Physical Sciences'),(3,'Accounting')");
 await db.query("insert into public.tutor_profiles(user_id,is_approved) values($1,true),($2,false)",[id(3),id(4)]);
 for(const n of [1,2]){
  await db.query("insert into private.learner_age_profiles(student_id,birth_date) values($1,'2000-01-01')",[id(n)]);
  await db.query("insert into private.learning_clearances(student_id,basis,recorded_by) values($1,'adult_declaration',$1)",[id(n)]);
 }
 await db.query("insert into public.bookings(id,student_id,tutor_id,subject_id,starts_at,status) values($1,$2,$3,1,now(),'confirmed'),($4,$2,$3,2,now(),'confirmed')",[id(10),id(1),id(3),id(11)]);
}
export async function setPlan(db,owner,tier) {
 await db.exec('reset role');
 await db.query("insert into private.memberships(owner,plan_id,period_start,period_end) select $1,id,now(),now()+interval '30 days' from private.billing_plans where audience=(select role from public.profiles where id=$1) and tier=$2 and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton) on conflict(owner) do update set plan_id=excluded.plan_id,period_start=excluded.period_start,period_end=excluded.period_end",[owner,tier]);
}

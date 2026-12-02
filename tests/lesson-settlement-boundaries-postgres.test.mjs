import test from'node:test';import assert from'node:assert/strict';import{PGlite}from'@electric-sql/pglite';import{buildLessonDatabase}from'./helpers/lessonDatabase.mjs';import{as,id,setPlan}from'./helpers/learningDatabase.mjs';
test('Lesson quote boundaries, mutual outcomes and support settlement protect original funding',async t=>{
 const db=new PGlite(),value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 const request=(day,mode='online',duration=60)=>value("select public.request_tutoring_booking($1,$2,1,date_trunc('day',now())+$3*interval '1 day'+interval '10 hours',$4,$5,'individual','') value",[id(3),id(1),day,duration,mode]);
 const quote=async booking=>(await value("select public.quote_my_lesson_checkout($1,'checkout') value",[booking])).quote;
 const pay=q=>value('select public.confirm_lesson_checkout($1,$2,$3) value',[q.bookingId,q.id,crypto.randomUUID()]);
 async function accept(booking,actor){await as(db,actor);return value("select public.respond_to_lesson_booking($1,'accept') value",[booking])}
 async function finish(booking){await db.exec('reset role');await db.query("update public.bookings set starts_at=now()-interval '2 hours',ends_at=now()-interval '1 hour' where id=$1",[booking])}
 try{
  await buildLessonDatabase(db);await db.query("insert into private.tutor_identity_claims(identity_key,owner) values('verified-fixture-identity',$1)",[id(3)]);await as(db,id(3));await value('select public.start_my_feature_trial($1) value',[crypto.randomUUID()]);
  let invited;
  await t.test('Tutor invitations require the student acceptance; Premium software and tutor trials supply no tuition',async()=>{
   invited=await request(1,'in-person',90);await assert.rejects(accept(invited,id(3)),/other participant/);
   await setPlan(db,id(1),'premium');const accepted=await accept(invited,id(1));assert.equal(accepted.status,'confirmed');assert.equal(accepted.booking.payment_secured,false);
   const q=await quote(invited);assert.equal(q.cashDueCents,75000);assert.equal(q.creditCents,0);assert.equal(q.commissionBps,1500);
   await as(db,id(2));await assert.rejects(quote(invited),/unavailable/);await as(db,id(5));await assert.rejects(quote(invited),error=>error.code==='42501');
  });
  await t.test('Changed commission, wrong booking and expired quotes never create a charge',async()=>{
   await as(db,id(1));const stale=await quote(invited);await setPlan(db,id(3),'premium');await as(db,id(1));await assert.rejects(pay(stale),/terms changed/);
   const fresh=await quote(invited);await assert.rejects(value('select public.confirm_lesson_checkout($1,$2,$3) value',[id(999),fresh.id,crypto.randomUUID()]),/unavailable/);
   await db.exec('reset role');await db.query("update public.bookings set starts_at=clock_timestamp()+interval '500 milliseconds' where id=$1",[invited]);await as(db,id(1));const expiring=await quote(invited);await new Promise(resolve=>setTimeout(resolve,550));await assert.rejects(pay(expiring),/expired|changed/);
   await db.exec('reset role');assert.equal(await value('select count(*)::int value from private.lesson_provider_receipts'),0);
  });
  await t.test('Two non-attendance responses refund original cash exactly once',async()=>{
   await as(db,id(1));const booking=await request(2);await accept(booking,id(3));await as(db,id(1));await pay(await quote(booking));await finish(booking);
   await as(db,id(1));assert.equal(await value("select public.confirm_lesson_outcome($1,false,'We agreed the lesson did not take place.') value",[booking]),'recorded');
   await as(db,id(3));assert.equal(await value("select public.confirm_lesson_outcome($1,false,'We agreed the lesson did not take place.') value",[booking]),'no_show');await value("select public.confirm_lesson_outcome($1,false,'We agreed the lesson did not take place.') value",[booking]);
   await db.exec('reset role');assert.equal(await value("select amount_cents value from private.billing_events where kind='refund' and target=$1",[booking]),40000);assert.equal(await value('select count(*)::int value from private.lesson_refunds where booking_id=$1',[booking]),1);
  });
  await t.test('Conflicting responses hold funds until support chooses one final settlement',async()=>{
   await as(db,id(1));const booking=await request(3);await accept(booking,id(3));await as(db,id(1));await pay(await quote(booking));await finish(booking);
   await as(db,id(1));await value("select public.confirm_lesson_outcome($1,true,'') value",[booking]);await as(db,id(3));assert.equal(await value("select public.confirm_lesson_outcome($1,false,'The lesson did not happen as scheduled.') value",[booking]),'disputed');
   await db.exec('reset role');assert.equal(await value('select state value from private.lesson_funds where booking_id=$1',[booking]),'disputed');await db.query('select private.settle_lesson($1,true)',[booking]);await assert.rejects(db.query('select private.settle_lesson($1,false)',[booking]),/different final settlement/);
   assert.equal(await value('select state value from private.lesson_funds where booking_id=$1',[booking]),'released');assert.equal(await value('select count(*)::int value from private.lesson_refunds where booking_id=$1',[booking]),0);
  });
 }finally{await db.close()}
});

import {readFile} from 'node:fs/promises';
import {buildLearningDatabase,seedLearner,id} from './learningDatabase.mjs';
export const lessonMigration='20261202221432_lesson_funding_contracts.sql';
export async function buildLessonDatabase(db,{migrate=true}={}){
 await buildLearningDatabase(db,['20261202124248_atomic_learning_quotas.sql','20261202124313_premium_feature_trial.sql','20261202172433_trusted_sandbox_payouts.sql','20261202175522_deployment_environment_isolation.sql','20261202205118_subscription_lifecycle.sql']);await seedLearner(db);
 for(const file of ['lesson-funding-base.sql','lesson-funding-functions.sql','lesson-request-wrapper.sql'])await db.exec(await readFile(new URL('../fixtures/'+file,import.meta.url),'utf8'));
 await db.query('delete from public.bookings');await db.query('insert into public.tutor_subjects(tutor_id,subject_id) values($1,1)',[id(3)]);
 await db.query('insert into public.tutor_booking_hours select $1,day,0,1440 from generate_series(1,7) day',[id(3)]);
 await db.query('insert into private.student_booking_hours select $1,day,0,1440 from generate_series(1,7) day',[id(1)]);
 await db.exec('create trigger refund_cancelled_lesson after update on public.bookings for each row execute function private.refund_cancelled_lesson()');
 if(migrate)await db.exec(await readFile(new URL('../../supabase/migrations/'+lessonMigration,import.meta.url),'utf8'));
}

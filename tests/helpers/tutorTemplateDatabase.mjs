import {readFile} from 'node:fs/promises';
import {buildLearningDatabase,seedLearner} from './learningDatabase.mjs';
export async function buildTutorTemplateDatabase(db){
 await buildLearningDatabase(db,['20261202124248_atomic_learning_quotas.sql','20261202124313_premium_feature_trial.sql','20261204104923_guardian_authorisation.sql','20261204111933_guardian_rpc_boundaries.sql','20261204113121_guardian_transition_locks.sql','20261204113545_guardian_renewal_sharing.sql']);await seedLearner(db);
 await db.exec(await readFile(new URL('../fixtures/personal-learning-base.sql',import.meta.url),'utf8'));
 for(const file of ['20261204143634_personal_learning_plans.sql','20261204154227_personal_plan_tutor_linking.sql','20261204195831_canonical_learning_progress.sql','20261205075502_tutor_template_library.sql','20261205082336_tutor_template_plan_scope.sql','20261205082623_tutor_template_retry_receipts.sql'])await db.exec(await readFile(new URL('../../supabase/migrations/'+file,import.meta.url),'utf8'));
}
export const reusableGoal={name:'Independent checkpoint',kind:'goal',focus:'Algebra',intendedContext:'Review the curriculum and adapt the task scope.',privacyReviewed:true,goal:{type:'score',title:'Solve equations independently',criteria:'Complete five comparable independent equations without any hints.',target:75,assessmentType:'tutor_checkpoint',requiredChecks:1,minGapDays:7,minQuestions:5,reviewAfterDays:28},lessonOutline:{}};

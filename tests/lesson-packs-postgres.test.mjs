import test from 'node:test';import {PGlite} from '@electric-sql/pglite';import {assertLessonPacks} from './helpers/lessonPackChecks.mjs';
test('Tutor-specific lesson packs are funded, immutable and reversible without free value',async t=>{const db=new PGlite();try{await assertLessonPacks(db,t)}finally{await db.close()}});

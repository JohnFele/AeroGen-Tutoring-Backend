import test from 'node:test';
import {PGlite} from '@electric-sql/pglite';
import {assertTutorEconomics} from './helpers/tutorEconomicsChecks.mjs';
test('Tutor economics remain owner-scoped, snapshot-based and independent of paid access',async t=>{const db=new PGlite();try{await assertTutorEconomics(db,t)}finally{await db.close()}});

import test from 'node:test';
import {PGlite} from '@electric-sql/pglite';
import {assertRecurrence} from './helpers/recurrenceChecks.mjs';
test('Recurrence belongs to the initiator and preserves independent lesson contracts',async t=>{const db=new PGlite();try{await assertRecurrence(db,t)}finally{await db.close()}});

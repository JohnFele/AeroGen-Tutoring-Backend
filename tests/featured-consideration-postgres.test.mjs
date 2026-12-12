import test from 'node:test';
import {PGlite} from '@electric-sql/pglite';
import {assertFeaturedConsideration} from './helpers/featuredConsiderationChecks.mjs';
test('Tutor consideration requests are scoped, retryable and independently reviewed',async t=>{const db=new PGlite();try{await assertFeaturedConsideration(db,t)}finally{await db.close()}});

import test from 'node:test';
import {PGlite} from '@electric-sql/pglite';
import {assertFeaturedEditorial} from './helpers/featuredEditorialChecks.mjs';
test('Featured editorial queues and fresh-review renewals enforce policy',async t=>{const db=new PGlite();try{await assertFeaturedEditorial(db,t)}finally{await db.close()}});

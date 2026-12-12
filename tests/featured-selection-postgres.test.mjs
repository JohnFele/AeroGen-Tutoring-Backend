import test from 'node:test';
import {PGlite} from '@electric-sql/pglite';
import {assertFeaturedSelection} from './helpers/featuredSelectionChecks.mjs';
test('Featured awards enforce audited independent review, current eligibility and exact expiry',async t=>{const db=new PGlite();try{await assertFeaturedSelection(db,t)}finally{await db.close()}});

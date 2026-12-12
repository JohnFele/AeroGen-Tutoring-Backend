import test from 'node:test';
import {PGlite} from '@electric-sql/pglite';
import {assertFeaturedDiscovery} from './helpers/featuredDiscoveryChecks.mjs';
test('Public Featured discovery is current, allowlisted and private by construction',async t=>{const db=new PGlite();try{await assertFeaturedDiscovery(db,t)}finally{await db.close()}});

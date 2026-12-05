import {createClient} from '@supabase/supabase-js';
import {ENV} from './env.config.js';
// Never pass this client to caller-supplied jobs. Resolve a user-scoped library
// locator/administrator upload reservation before requesting any private bytes.
export function createLibraryStorageClient(){
 if(!ENV.SUPABASE_SECRET_KEY)throw Object.assign(Error('Private attachments are temporarily unavailable. Configure the server-only Supabase key.'),{code:'PT503'});
 return createClient(ENV.SUPABASE_URL,ENV.SUPABASE_SECRET_KEY,{auth:{autoRefreshToken:false,persistSession:false}});
}

-- Minimal local Storage service schema; hosted verification uses the real Storage service.
create schema storage;
create table storage.buckets(id text primary key,name text,public boolean,file_size_limit bigint,allowed_mime_types text[]);
create table storage.objects(id uuid primary key default gen_random_uuid(),bucket_id text references storage.buckets(id),name text,metadata jsonb,unique(bucket_id,name));
alter table storage.objects enable row level security;
grant usage on schema storage to anon,authenticated;
grant select,insert,delete on storage.objects to anon,authenticated;
create function storage.allow_only_operation(expected text) returns boolean language sql stable as $$select coalesce(regexp_replace(current_setting('storage.operation',true),'^storage\.','')=regexp_replace(expected,'^storage\.',''),false)$$;
create function storage.allow_any_operation(expected text[]) returns boolean language sql stable as $$select coalesce(bool_or(storage.allow_only_operation(value)),false) from unnest(expected)value$$;

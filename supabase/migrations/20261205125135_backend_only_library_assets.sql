-- Storage deployments differ in operation markers. Keep private bytes behind the
-- authenticated backend, whose user-scoped RPC checks precede privileged I/O.
drop policy library_asset_read on storage.objects;
drop policy library_asset_upload on storage.objects;
drop policy library_asset_delete on storage.objects;
drop policy library_asset_isolation on storage.objects;
create policy library_assets_backend_only on storage.objects as restrictive for all to anon,authenticated
 using(bucket_id<>'tutor-library-assets') with check(bucket_id<>'tutor-library-assets');
drop function private.library_asset_allowed(text,boolean);
notify pgrst,'reload schema';

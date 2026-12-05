# Protected tutor resources (JOH-26)

Library access uses the approved tutor's current effective Free, Pro or Premium entitlement, including eligible feature-only trials. Locked responses include public descriptive metadata, not sections, lessons, private attachment metadata or quiz answers. Platform, goal-setting and safeguarding essentials must remain Free, enforced in PostgreSQL. Public HTTPS references remain public and are labelled with publisher terms; they are not exclusive paid material.

## Delivery boundaries

- Both `20261205122419_protected_tutor_resource_delivery.sql` and `20261205125135_backend_only_library_assets.sql` are required, in order. The second replaces the initial operation-specific Storage policies with backend-only delivery.
- Supabase MCP recorded these applied migrations under the same names with hosted versions `20261205124113` and `20261205133854`. Match by name when reconciling hosted history; do not apply them twice.
- Public RPCs are invoker wrappers over guarded private functions. The old library entry point is revoked. Every course action and download checks current approval, publication, entitlement and, where supplied, content revision.
- `GET /api/v1/workspace/resources/:id/download?version=:version` generates Markdown from current database content. It does not ship an embedded frontend copy of paid resources.
- `GET /api/v1/workspace/resources/:id/assets/:asset` obtains a locator through the authenticated caller's RPC, fetches bytes with a server-only client, then checks permission again before returning them. Clients cannot choose a bucket, object path or owner. Responses use private/no-store, attachment disposition and nosniff headers.
- `tutor-library-assets` is private. Restrictive RLS blocks all direct end-user Storage reads, uploads, deletes, listing and signing, even if another permissive policy exists. No signed download URLs are issued. Other buckets are unaffected.
- `SUPABASE_SECRET_KEY` is required on the backend for attachment byte I/O. Keep it in the backend/Render environment only. User-scoped RPCs, not this privileged client, determine permission.

## Authoring and cleanup

Existing staff/MFA middleware and database checks protect POST/GET/DELETE `/api/v1/admin/resources/:id/assets[/:asset]`. Uploads reserve a server-generated UUID/path, store the file, then verify Storage metadata before making it available. Pending/failed assets remain invisible. Delete hides an asset before file removal and completes metadata cleanup afterward; retry cleanup if the file service fails. Upload/delete actions use shared confirmation handling. Admin editor improvements are JOH-27.

Staff attachments allow PDF, UTF-8 TXT and Markdown, up to 5 MB each and ten per item. The server checks encoded bytes, extension, declared MIME, PDF magic and obvious active PDF features. This bounded allowlist is not an antivirus/CDR service; add scanning before accepting untrusted publishers. Text is rendered as React text, never raw HTML.

## Completion and client state

Browser imports are labelled unverified and cannot unlock content or count as trusted Featured training. Only a successful server-checked quiz sets verified completion for the current course version. Downgrades/expiry filter inaccessible course completion from the current view while preserving stored history. Training never creates learner academic evidence.

The resource cache is owner-scoped and lease-limited, reacts to entitlement changes and expiry, and rejects responses from a different signed-in account. Download errors use shared alerts and task-level loading; they do not invalidate the dashboard background. Downloaded copies cannot be revoked after delivery.

## Verification

Run `node --test tests/resource-delivery-api.test.mjs tests/resource-delivery-postgres.test.mjs` for API and PostgreSQL boundaries. `tests/fixtures/resource-delivery-hosted-smoke.sql` is explicitly rollback-only and exercises hosted RPCs. Live Storage verification must use temporary fixture-owned accounts/files, remove objects with the Storage API, and remove only fixture financial dependencies before deleting the Auth account.

Browser coverage in the workspace's `tasks/resource-delivery-browser.mjs` exercises real React/Express/Postgres gates with a stubbed private byte transport: locked payloads, guessed downloads, authorised Markdown/attachments, archive denial, trial expiry, no background reload, and mobile dark-mode Free guidance. A separate live Supabase check verified authorised backend delivery, denied direct Storage/list/sign/public access and denied delivery after downgrade. These test helpers never print credentials or send confirmation emails.

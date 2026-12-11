# Resource curation and contextual guidance (JOH-27)

Admin dashboard → Tutor resources & courses separates **publication** (Draft, Published, Archived), **audience** (Approved tutors or Staff-only reference), and **minimum package** (Free, Pro, Premium). This remains a tutor-development library; it does not create a student resource portal. Staff-only references are accessible through the protected editor, not sold as tutor benefits.

## Publication and access

- Saving a published revision requires an explicit content/access review checkbox and `publication_reviewed: true`. Native/shared form validation and the existing complete server validator both remain in place. Empty section bodies, incomplete quizzes, duplicate answers and unknown fields are rejected. A valid draft can be hidden while revisions are prepared; saving Draft on a previously published item hides it immediately.
- Essential platform, safeguarding and goal-setting items remain Free with the Approved tutors audience. Both controls are disabled in the editor and constrained by PostgreSQL. Admin requests cannot change this by hiding the controls or altering payloads.
- Publication and audience are enforced in library JSON, direct body/quiz RPCs and private attachment delivery. Only published tutor-audience content is shown as a tutor benefit. Locked cards show safe descriptive metadata and actual package labels; no paid content is embedded in the frontend. Unavailable deep links explain the state without exposing bodies.
- Existing admin MFA checks apply to all editor, history and attachment endpoints. This ticket neither changes authentication rules nor enables live payments or the guardian policy.

## History and course revisions

`private.tutor_library_history` stores a baseline of the existing catalogue plus append-only snapshots from each item insert/update. Each entry includes the item revision, content revision, actor, timestamp and complete content/access snapshot. Browser roles have no direct table privileges; admin/MFA-only invoker RPC wrappers expose history in pages of 20 using a version cursor. Stale expected versions cannot overwrite a newer revision.

Changing lessons increments the course content version. Prior quizzes remain stored against the old content version and do not silently complete the revised course. Metadata-only changes preserve current completion. Quiz/training progress never creates learner goals, results or evidence. History is read-only; an admin edits the current revision rather than restoring stale access settings silently.

Protected attachments can be added/removed on an already saved resource/course. The editor uses JOH-26's validated staff APIs, clear upload state, shared confirmation and inline errors. Failed uploads never become published attachments. File changes patch attachment metadata only; they cannot publish unsaved editor text. Attachment byte storage follows the existing private backend delivery rules and requires the server-only Supabase key.

## Learner context and UI updates

Assessment, skill and habit guidance all link to the essential Free goal-design guide or interactive goal-setting lab. Links retain the original plan, learner selector and detail section. Practice saves only a server-checked training completion, and its return button opens the original learner plan. Explicit learner access and goal agreement remain required.

Save/archive/file receipts update the affected admin card in the owner-scoped cache. Only that item's history cache is invalidated. The library-change signal refreshes resource consumers without reloading the document or academic dashboard background. Loading, alerts, forms and dashboard-only light/dark themes use existing shared components.

## Verification

- `node --test tests/resource-curation-api.test.mjs tests/resource-curation-postgres.test.mjs` covers bounded history, review-required publication, Free/Pro visibility, direct RPC denial, staff audience, essential Free controls, stale writes, course revisions and academic-data separation.
- `tests/fixtures/resource-curation-hosted-smoke.sql` creates temporary fixture records and simulates the signed MFA-claim shape within a rollback-only transaction. It tests hosted RPC/role guards; it does not exercise an actual Auth MFA login. All users, resources and audit rows roll back.
- `tests/browser/resource-curation-preview.html` runs real admin/tutor components. The workspace's `tasks/resource-curation-browser.mjs` drives Chrome against real Express and disposable native PostgreSQL, with private file transport simulated locally. It covers publication validation, file upload/removal, refreshed history, one background catalogue read across mutations, Free guidance, interactive practice, exact return-to-plan and mobile dark-mode controls.

Migration: `20261211084928_curated_library_publication.sql`, applied by Supabase MCP as `curated_library_publication`, hosted version `20261211085538`. Reconcile by migration name instead of applying it twice. Neither deployment nor Git publication is automatic.

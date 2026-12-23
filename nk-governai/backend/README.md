# NK GovernAI backend foundation (candidate, not deployed)

This branch intentionally preserves the public static sandbox. No credentials, production data or project-specific connection values are present.

## Provisioning gate

1. Obtain confirmation of the personal/dedicated Supabase organization and a zero-cost project quote. Do not reuse CPD Platform or add billable resources.
2. Verify the new project is healthy; inspect schemas, Data API exposed schemas, auth configuration and Storage.
3. Apply `foundation-draft.sql` only to that isolated sandbox after reviewing the actual project configuration. It creates six application tables, server-side deterministic policy evaluation, approval separation, an append-only audit write path, and a private evidence bucket. The rule version is a draft; no real execution is enabled.
4. Configure Supabase Auth and restrict sign-up/invitation according to the owner's intended audience. Never include secret/service_role keys in frontend source. Use only the project's publishable key.
5. Integrate the authenticated workspace with public RPCs and RLS-scoped queries. Keep the public demo separate. Add the evidence uploader with private Storage paths `<workspace-uuid>/<request-uuid>/<random-file-id>` and never enable upsert.
6. Complete database advisors, runtime and isolation tests, then merge only after verification.

## Test matrix (must be run before production claims)

| Test | Expected result |
| --- | --- |
| Unauthenticated GET/RPC | No workspace/requests/evidence access; unauthorized writes are rejected |
| User A and User B own separate workspaces | Neither can query or modify the other's records/files |
| Direct request or audit INSERT/UPDATE/DELETE via Data API | Denied |
| Owner creates demo workspace | Owner membership + six isolated demo agents + audit entry |
| Internal report by Executive Agent, synthetic data | Allowed, server-computed score, audit entry, no real execution |
| External sharing by Compliance Agent, synthetic data, approved simulated destination | Pending approval, server-imposed minimum risk score 12 |
| Restricted data / unknown destination / incompatible agent | Blocked, audit entry |
| Requester attempts own approval (even owner role) | Denied |
| Separate reviewer approves with reason | Atomic status transition and audit entry |
| Try to approve again or alter an already closed request | Denied |
| Private evidence upload and retrieval | Workspace members can access only authorized workspace objects |
| Cross-workspace file and evidence path / direct overwrite | Denied |
| Browser refresh; authenticated session | Saved requests, approvals and immutable-to-client audit events reloaded |
| Actual user login flow and MFA/security review | Verified before any real data |
| Supabase database security/performance advisors | Review all findings; remediate material findings |

## Known limitations

SQL has been drafted but not executed on a PostgreSQL/Supabase instance. No auth user has been created, no project has been provisioned, no frontend backend integration has been deployed, no actual agents are connected, and no institutional data is permitted. Audit events are append-only to browser roles but not cryptographically tamper-proof against database administrators. The fixed decision engine is a controlled sandbox, not an externally validated policy mapping or certification claim. Workspace membership changes and evidence management need dedicated UI and tests. No personal or hospital files should be uploaded at this stage.

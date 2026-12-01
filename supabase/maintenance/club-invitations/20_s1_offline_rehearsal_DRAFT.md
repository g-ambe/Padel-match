# TASK-08-02 / S1 isolated runner and legacy RPC compatibility (DRAFT)
2026-12-01 JST. Issue #262 / PR #273, starting HEAD e3fbe07be3f646ecf2996e69d84fad49d929afa7. **No live Stage DDL/DML; no production; no merge/deploy.** This runner is for rollback-only rehearsal, not a release package.

## S0 archive and workflow boundary
Fixed verified S0 Release 464221153, asset 815512216, source 7d594000c933256003aa8577016fc2dc6b39638d, SHA256 574aa89dcd8af9c8a5aad716fe4e5f39cacb7ee44c41148c1cb853cc9291d9f0, 411088 bytes, 73 tables, Stage ref zzjwpresqkefnyjyisgd, non-synthetic, draft and restore-success marker. Rechecked via Release metadata. No archive download in this chat.
- Existing workflow cloud-db-backup.yml, exact branch task-08-02/club-invitations, new explicit stage_confirm=padel-hub-staging-s1-rehearsal. Existing production and Stage backup/restore/probe job conditions unchanged. Separate PR synthetic runner checks without secrets. Actual S1 job requires successful runner checks and stage-backup Environment; no automatic PR real-data replay.
- Download step: fixed Release/asset IDs, Stage identity, source, original run tag, hash/size, verified draft marker; GET only; metadata rechecked after download. Contents:write at job level is reused for GitHub unpublished Draft access (no PAT); only download step receives GH_TOKEN explicitly, checkout persist-credentials false. This is not a server-enforced read-only permission; independent review required. No Release update/create/delete/publish.
- Restore step receives ONLY Stage backup passphrase, not DB URL or GitHub token. Explicit forbidden credential checks, exact pinned candidate checksum; private temp directory, unique local project, no pre-existing objects, existing S0 restore engine and network disconnect. Verify all 73 tables and manifest definitions/roles/FKs before candidate, run exact candidate over local Unix socket as postgres, require rollback sentinel; after rollback compare table/schema inventory, rows/values, catalog, roles, history and FK checks. No raw results/errors or plaintext artifacts. Scoped project cleanup + private workdir cleanup. This does not prove sequence state or full platform recovery. No external Auth/SMTP/HTTP test. No commit path.
- Candidate may fail from restored baseline fingerprint or original preflight/hash/SQL; do not loosen checks just to pass. Failure is evidence, not approval to execute on live Stage. Runner guards have 11 synthetic tests; actual CI and independent review pending at authoring. Do not dispatch real archive replay before those pass and exact new HEAD is independently reviewed.

## Legacy entry points / current source inventory
Actual Stage READ ONLY (same history74/hash 02059ebfb06f8133732dbacf26716d67). Direct textual references in public/security_private functions to security_private.create_round/delete_match: exactly the two existing public wrappers, authenticated EXECUTE true, wrappers SECURITY INVOKER. The internal SECURITY DEFINER entry points also permit authenticated EXECUTE (see 19). This is a bounded source scan, not proof that dynamic SQL/other schema callers are absent.
| Table | authenticated table INSERT/UPDATE/DELETE | any-column INSERT/UPDATE |
|---|---|---|
| rounds | false/false/false | false/false |
| matches | false/false/false | false/true |
| match_players | false/false/false | false/false |
| match_results | true/true/true | true/true |

Current branch sources:
- lib/event-fixed-pairs.ts:38 uses new create_friendly_round(p_request) or create_fixed_pair_round, not the old four-argument overload.
- lib/round-lineup.ts:64,76 uses new expected snapshot/request ID delete and versioned score RPC.
- app/events/[id]/page.tsx:901-918 still has direct score/complete paths; 1294-1305 direct round/match/player insert; 1357-1358 direct player delete/insert. These need conditional path/role verification, not blanket grants. Stage ACL denies those direct round/player writes. 1044 video direct update is a separate later contract.
- app/team-matches/[id]/page.tsx:261 uses separate team card deletion (RPC or event_team_matches); do not redirect team operations to ordinary lineup RPC.
- Deployed Stage Worker exact revision, all old/private RPC call sites, 11 score definitions and non-auto direct paths still unresolved. No app change yet.

## Proposed compatibility strategy (not executable migration)
1. Keep original manual generation semantics when safe; old manual route must still use Stage authorization, event lock, active participants, uniqueness and parentage. Determine actual frontend call contract and never grant missing direct DML as a workaround.
2. For auto events, do not let old create/delete internal SECURITY DEFINER entry points bypass new revision/request snapshot, fixed history or audit. The old signatures do not carry all required expectations. Prefer explicit old-auto refusal with Japanese reload/update instruction at internal entry point under the same event lock, only after verifying all supported Stage clients use new contracts; do not silently generate missing audit/expectations. A compatibility adapter is acceptable only if all required input and replay semantics can be proven. Public wrapper-only closure is insufficient. Retain old signatures where needed for manual or client compatibility; do not remove endpoints indiscriminately.
3. Check direct score insert/update/delete and other authorized SECURITY DEFINER paths with editing OFF and isolated ON. Legacy score changes must respect uniqueness, saved result/GP semantics and new lineup revision guards; no past score correction. Verify all actual callers, old/new Worker compatibility, real Auth roles, locking, idempotency and no unauthorized data changes. If no safe legacy/old Worker compatibility, S1 remains NO-GO. Do not choose a permanent refusal policy without evidence and review.
4. No Stage live apply, no editing ON, no production or invite delivery before separate approval. Keep existing S0 evidence and Draft state. Project #2 synchronization unavailable.

## Remaining
CI synthetic tests, independent review, isolated DDL execution, old RPC patch and positive/negative behavior tests, full role/HTTP/browser regression, final Stage migration package/recording and fresh backup. No TS/OpenNext build this turn because no application change; final integration checks are still required.

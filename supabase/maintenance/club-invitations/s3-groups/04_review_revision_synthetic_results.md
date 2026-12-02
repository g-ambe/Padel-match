# Stage S3 revision / H52: synthetic evidence (2026-12-02)

Base `aed14db55f4f7893ef704500da91d7c422356a15`. SQL 02 and 03 are SQL code blocks (trailing blank line removed) from PR comments 7305031036 and 7305063624. They are unapproved review candidates, not migrations and not standalone scripts. Do not execute them on a hosted database. Original H51/H52 and existing candidates are unchanged.

SHA256:
- 02: `82a964087981b7f1521a7e85daef02aadd69c66fc9e9c5930bc4995e31b41a5d`
- 03: `bec2e1ca2dac5ed996991ebf65d9de43942c90a4ce79b0781d4c8dfa15d1194a`

`node --test tests/task08-stage-revision-synthetic.test.cjs`: 4/4 PASS on ephemeral in-memory PGlite, synthetic records and claims. The test-only transaction wrapper uses one PGlite connection, BEGIN, SET LOCAL and unconditional ROLLBACK in finally. It never accepts a connection string and cannot connect to Stage. This is not a production runner, does not make either SQL safe to execute standalone and does not establish an approved Stage procedure.

- Recalculated MD5 for H08 legacy review `b135f4f631f2edb3c8dd687180c54e2e`, named review `b2c99a353113bad278cea87abd24f83e`, 0039 lock `406757f4aa4c9cd7d1f7b82a588e4215` and FK guard `9e537bae4c7ae90b9d0c2d6c0058d5b1` from checked-in function bodies. Matching the recorded fingerprint does not independently establish the live catalog.
- S2 synthetic schema plus exact H08 legacy review, recorded named review and simulated service_role ACL: actual SQL 02 and 01 execute in one transaction; public ACL and private service_role denial asserted. ROLLBACK restores original function and ACL; injected error and repeated application roll back. Third-party and cross-club H08 refusal preserve pending state and avoid merge.
- Actual SQL 03 rejects the fixture's deliberately non-Stage migration history. Earlier S3 changes roll back. This is only a fail-closed guard test, not H52 successful execution or SQL/dynamic-body validation.

BLOCKED: Stage-specific merge body with hash `1ad98da04d2274cb53b47747650ca68d` and full synthetic 74-row migration history were not provided in the identified checked-in sources. 0039 merge body has a different hash; inventing a body or weakening the candidate guards would invalidate the requested test. Therefore H52 normal application, exact 15-FK and unknown/missing/changed FK tests, image/score concurrency, lock timeout/retry, official scores/audit/restore on the new candidate remain unverified. The existing synthetic production-shaped H52 tests are not evidence for Stage H52. Real Auth/HTTP and live Stage contract remain unverified. Need the already-approved Stage function body and migration metadata supplied through a safe authorized source, and a separate synthetic multi-connection PostgreSQL fixture; do not retrieve or use S0 or connect to Stage for this task. Stage release remains NO-GO.

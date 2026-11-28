# OCI migration review — 2026-11-28

**Production cutover: NO-GO.** The existing OCI API remains on published commit `43f2d13df0232dddbaa9d68b0d586718193a77ea`. Runtime fixes in this draft have not been deployed. Do not publish the mobile app, retire Render, run the general migration runner or change RevenueCat delivery yet.

## Verified and preserved

The original P0–P2 receipts and the P0-02 candidate were preserved. In particular the frozen candidate manifest remains SHA-256 `7a1d822a4417f26b4892487db7880ab141dd109ff983a2788c963bb0dbafce4d`; the final historical catalog run remains `c20392c7350aa939a8ee0dd8fa5e1fa7680c67c1965355654e9b905e6ed31091`. This review adds migration evidence; it does not change the original P0-02 NOT ACCEPTED status or certify unpublished candidate code.

The running OCI API uses the root-protected JSON loaded by `launch.mjs`; its modification predates API startup. A dedicated connection using that same configuration was matched by the independently project-pinned Supabase connector using a fresh application-name challenge, database, login, PID and transaction start. Both `current_user` and `session_user` are `postgres`. The role is not superuser, but has CREATE ROLE, CREATE DATABASE, REPLICATION and BYPASSRLS authority. The read-only runner identity/privilege gate passed. Fresh historical schema preflight returned `SCHEMA_ONLY_ELIGIBLE`, 17 applied migrations, absent proposed column, no owner lock waiters and no other long transaction. **Schema-only approval remains separate; no schema change was made.**

The role is too privileged for a public API. Plan a separate least-privilege runtime role and migration role, rehearse grants against the full application contract and rotate through a controlled release. Do not revoke privileges opportunistically on the running service.

## Deployment safeguards

The server's polling pipeline was hardened without rebuilding/restarting the API. A root-owned mode-600 `/etc/kryno/approved-revision` now pins the existing revision. A different GitHub main SHA is held until explicitly approved. Database directory/migration-runner changes are always held for separate review. Automatic application deployment no longer invokes the general migration runner.

Candidate builds run as `kryno-build` in a bounded transient systemd service: 512 MB RAM, 768 MB swap, 25% CPU, 128 tasks, 20-minute limit, no home-directory access or privilege escalation, and only the build directory writable. Runtime secrets remain unreadable to that user. Build, smoke-test and syntax failures happen before promotion. Root-owned release staging is renamed atomically only after the complete marker and artifact hashes are written. Incomplete or modified cached artifacts fail closed.

Release switching handles restart failure, readiness failure and termination by restoring the previous link and restarting/checking it. Eight isolated assertions passed: failed restart rollback, failed readiness rollback, healthy promotion, missing candidate preservation, incomplete artifact rejection, valid artifact acceptance, altered artifact rejection and termination rollback. They used temporary local directories and mocked service/health functions. A production rollback outage drill was not performed; the live API PID and restart count stayed unchanged. Resource limits and full future-build execution have not yet been exercised by an actual new deployment.

## Runtime findings and prepared changes

- **Billing replay: FAIL on the running release.** With two disposable users, an accepted purchase followed by expiration and replay of the original purchase incorrectly reactivated entitlement. No real store transaction occurred. All fixture users, billing events and the uploaded object were cleaned up. The fix requires a stable provider event ID and source timestamp, returns on a processed duplicate, serializes distinct events per user and ignores older events. Seven isolated PostgreSQL checks passed, plus the portable integration rehearsal. It is prepared in this draft, not deployed to either host.
- **Readiness: FAIL intermittently.** Cold TLS/authentication connection setup measured 2.48–3.18 seconds; cold query totals were 2.85–3.58 seconds. Reused queries took 0.36–0.40 seconds. The database pool previously removed all idle connections at 30 seconds, and startup did not warm it. The draft warms the database before listening, retains one idle connection, enables TCP keepalive, handles idle-pool errors without logging credentials and makes the pool cap configurable. An isolated pool retained one idle connection after 32 seconds and then queried in 363 ms. The three-second readiness timeout is unchanged. This is a targeted mitigation for measured connection churn, not proof of immunity to network/database outages.
- **Dual-host cleanup: FAIL safety assessment.** The five-second `coupleLiveService.sweep()` runs in every process, issues database cleanup writes, revisits RTC-cleanup rows and may repeat room removal and relay notifications. A `COUPLE_CLEANUP_ENABLED` switch is prepared, defaulting to the current behavior. Set it false on OCI during overlap, keep Render as the sole cleanup owner, then transfer ownership once after routing cutover. This flag is not yet deployed.
- **Mixed-host realtime: NO-GO.** Relay connections, active-call maps, ring/disconnect timers and login throttles are local to each process. Shared PostgreSQL and Redis rate limiting do not provide cross-host WebSocket fan-out. Avoid mixed client endpoints or implement/rehearse shared relay coordination before a gradual migration. Historical local two-process authorization receipts do not prove cross-host delivery.

## Targeted hosted checks

PASS: login for two new preverified fixtures, refresh-token rotation, two authenticated WebSockets, authenticated heartbeat, encrypted-envelope message send/live delivery/inbox/ACK, 1 KB encrypted R2 upload and byte-exact recipient download, audio and video invite/accept/token/end control plane, authenticated sandbox webhook and entitlement read. These use synthetic ciphertext; no client cryptographic decryption, email-delivery, store purchase, microphone/camera media or disposable-device FCM delivery is certified.

PENDING: real push receipt, two-party voice/video media and store sandbox purchase/renewal. Existing personal/device sessions were not replaced. RevenueCat opened at a login page, not an authenticated project. Its current URL/filter/header configuration could not be inspected. The Cloudflare connector added later belongs to a different account; the in-session browser verification of the correct zone remains the available configuration evidence.

## Micro measurements

A bounded 70-second probe used 28 liveness requests, 6 dependency-readiness requests and 8 short unauthenticated WebSocket connections. All liveness requests passed. At concurrency four, liveness p50/p95 were 325/872 ms. Readiness at concurrency two had p50/p95 721/3330 ms, with 5 HTTP 200 and 1 HTTP 503. Authenticated single-user login took 3.6–4.0 seconds, refresh 3.8 seconds and message submission 5.7 seconds. This is a small migration sample, not a throughput capacity certificate.

API average CPU was approximately 0.5% of one CPU over the probe; VM steal time was 3.2%. Sampled API resident memory peaked at 95 MiB, minimum VM available memory was 509 MiB, total swap use was about 127 MiB and the API had about 49 MiB in swap. Swap was already present at test start and did not grow materially. At most two API-to-database TCP sockets were observed. The running pool's internal idle/waiting counters are not exposed and were not inferred from TCP counts. The isolated pool test reported total/idle/waiting `1/1/0`. PID and restart count did not change. No saturation or stress-to-failure test was performed.

## Network, backups and uptime

Cloudflare's API-specific Strict origin-TLS rule and proxied API A record were verified in the correct authenticated browser. SSH remains key-only, current-IP-restricted by OCI; runtime/admin ports remain loopback-only. Linux web ingress was narrowed to official Cloudflare IPv4 ranges; a bounded direct-origin HTTPS probe timed out as expected, while Cloudflare route requests succeeded. Maintain these ranges. Keep DNS proxied so HTTP ACME validation reaches Caddy through Cloudflare. No public origin bypass is required for renewal.

Encrypted off-server snapshots were created on the operator's workstation for server configuration, the `public` application database, and persistent administrator SSH key. AES-256-GCM ciphertext and Windows CurrentUser DPAPI-wrapped keys are ACL protected. Decrypt/hash round-trips passed; `pg_restore --list` read 242 archive entries, including 35 table-data entries, without plaintext files. This is an integrity/catalog check, not a full database restore drill. The database backup excludes managed Supabase/internal schemas and R2 media objects. A current-user Windows task now runs the same backup daily at 09:00 India Standard Time, when signed in with network available; the first job passed. ISP IP changes require an OCI SSH-rule update, so review last-job status and snapshot age. DPAPI recovery currently depends on the operator Windows profile; arrange a separate portable encrypted recovery copy before claiming workstation-loss recovery. Independent recovery and backup-failure paging remain gates.

External uptime monitoring is active in the public `enterprisesshrisit-cyber/kryno-uptime` repository, using standard free Ubuntu GitHub Actions runners with bounded HTTPS health/readiness checks every five minutes. The first manual run passed. No secrets, cache/artifact storage or paid runner is used. GitHub schedule delays/inactivity disablement and unverified alert-email delivery mean it is best-effort monitoring.

A fresh non-provisioning OCI capacity report for Mumbai AD-1 returned `OUT_OF_HOST_CAPACITY` for Always Free `VM.Standard.A1.Flex`, 2 OCPUs and 12 GB RAM. No A1 VM was created, no Micro was stopped/terminated and no account upgrade occurred. Idle Always Free compute can be reclaimed. Backups, DNS recreation and the recovery runbook mitigate recovery time; neither uptime requests nor artificial workload should be used as a promise or evasion of reclamation.

Temporary credential transfer-file deletion was rejected by automatic approval review as **blocked by policy**. No workaround was attempted. Required runtime credentials and persistent SSH keys remain intact; protected local and remote transfer copies need operator cleanup through an approved process.

## Safe RevenueCat cutover sequence

1. Inspect the existing integration's environment/app filters and authentication header in the actual RevenueCat account; do not reveal or rotate the secret.
2. Deploy and verify duplicate/stale-event handling on every host that can receive billing events. The old Render handler is still unsafe, so fixing OCI alone is insufficient during overlap.
3. Deliver a provider dashboard sandbox test to the candidate endpoint, using disposable users. Verify a retry cannot alter state and reconcile the existing latest entitlement against provider state. Do not replay retained subscriber events experimentally.
4. Change the URL of the **existing** integration to `https://api.kryno.in/api/billing/revenuecat/webhook` once. Do not add a second production integration for the same event stream. Keep the same auth secret/filter settings. Coordinate provider retries with the idempotent handler.
5. Obtain final client-release/cutover approval, move all affected clients to one realtime host, monitor and reconcile, then seek separate approval to retire Render.

The draft mobile build profiles pin all three API-origin environment variables to OCI. The isolated Android QA build is separate from installed applications; no public publishing is authorized. Confirm its final package/bundle receipt before any device install.

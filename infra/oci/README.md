# KRYNO on OCI Always Free

**Latest decision: production cutover NO-GO.** Read [the migration review](MIGRATION-REVIEW.md) for current evidence, blockers and prepared runtime fixes. The existing API release is unchanged.

The backend is live at `https://api.kryno.in`. OCI's Mumbai home region had no A1 capacity when provisioning 2 OCPUs / 12 GB RAM on 2026-11-28. The deployed fallback is an Always Free `VM.Standard.E2.1.Micro`, Ubuntu 24.04 Minimal x86_64, 1 GB RAM, approximately 47 GB boot volume and 2 GB swap. No account upgrade, trial-only resource, load balancer, NAT gateway, paid monitoring or additional paid storage was created. Keep the account on Free Tier and allocations within its Always Free limits.

## Runtime and deployment

- Node 22.23.5, Caddy, systemd, fail2ban and automatic Ubuntu security updates.
- Runtime user `kryno`; build user `kryno-build` cannot read runtime secrets.
- API binds `127.0.0.1:8080`. Caddy handles HTTPS and WebSocket proxying.
- OCI security list allows SSH from the administrator's current IPv4 `/32`, plus public TCP 80/443. Update the OCI SSH rule after an ISP IP change. Linux permits key-based SSH; its firewall deliberately does not repeat the changing source-IP filter. Root/password SSH logins are disabled.
- Cloudflare Free proxies the `api` A record to the instance. A Configuration Rule matching `(http.host eq "api.kryno.in")` sets SSL to **Strict**, without changing the apex website's encryption mode. Caddy trusts visitor IP headers only from official Cloudflare ranges.
- GitHub `main` is polled every two minutes. Builds use the public repository and require no GitHub token or paid runner. Releases are root-owned under `/opt/kryno/releases/<sha>`, selected through `/opt/kryno/current`.
- Deployments require a root-owned approved revision, reject database/runner changes, test a bounded candidate build and atomically promote only complete artifacts. Automatic deployments never run database migrations. Failed activation restores and checks the previous release. Schema changes require separate approval.
- The same published commit as Render, `43f2d13df0232dddbaa9d68b0d586718193a77ea`, was deployed. Changes from unpublished checkouts were excluded.

## Secrets and database TLS

The server uses `/etc/kryno/environment.json` and `/etc/kryno/firebase-service-account.json`, owned by `root:kryno` with mode `640`. Copy the existing environment through a private, authenticated channel. Do not commit environment files, private SSH keys, Firebase credentials or database URLs.

`supabase-ca.crt` is the public CA downloaded from the authenticated project's database settings, at `https://supabase-downloads.s3-ap-southeast-1.amazonaws.com/prod/ssl/prod-ca-2021.crt`. Install it at `/etc/kryno/supabase-ca.crt`. Both API and migration units set `NODE_EXTRA_CA_CERTS` before Node starts. Set `DATABASE_SSL=true` and `DATABASE_SSL_REJECT_UNAUTHORIZED=true`. A strict PostgreSQL `select 1` probe passed on the deployed server.

Supabase, Upstash Redis, Cloudflare R2, Resend, LiveKit, Sentry and RevenueCat configuration remains with the existing providers. This migration does not change their plans or billing. `APP_BASE_URL` is `https://api.kryno.in`; host binding and local storage paths are set by `launch.mjs`.

## Reconstructing a server

Provision only a shape/boot volume visibly eligible for Always Free in the account's home region. Add the administrator's public SSH key and OCI security-list rules before hardening Linux. Do not rerun provisioning against the current healthy instance.

1. Upload this directory to `/home/ubuntu/oci-deployment` and run `sudo bash /home/ubuntu/oci-deployment/bootstrap.sh ADMIN_IPV4/32`.
2. Privately install the two credential JSON files above, with owner `root:kryno` and mode `640`. Set the strict database TLS flags and production URL.
3. Install the public CA, launcher and units:

   ```sh
   sudo install -o root -g kryno -m 644 /home/ubuntu/oci-deployment/supabase-ca.crt /etc/kryno/supabase-ca.crt
   sudo install -d -o root -g root -m 755 /usr/local/lib/kryno
   sudo install -o root -g root -m 644 /home/ubuntu/oci-deployment/launch.mjs /usr/local/lib/kryno/launch.mjs
   sudo install -o root -g root -m 644 /home/ubuntu/oci-deployment/*.service /home/ubuntu/oci-deployment/*.timer /etc/systemd/system/
   sudo install -o root -g root -m 755 /home/ubuntu/oci-deployment/deploy.sh /usr/local/sbin/kryno-deploy
   sudo install -o root -g root -m 755 /home/ubuntu/oci-deployment/watchdog.sh /usr/local/sbin/kryno-monitor
   sudo systemctl daemon-reload
   # First release installation/bootstrap and any schema work require a separate
   # reviewed step. Never use the general migration runner during this review.
   ```

4. After installing the reviewed initial release, write its full SHA to root-owned mode-600 `/etc/kryno/approved-revision`. Point the API hostname at the VM, run `sudo bash /home/ubuntu/oci-deployment/enable-services.sh api.kryno.in`, verify the origin certificate, then enable Cloudflare proxying with the hostname-specific Strict TLS rule. Apply `restrict-origin.sh` to restrict Linux web ingress to Cloudflare.
5. Confirm the checks below, reboot normally, then verify SSH, HTTPS and all timers again.

## Operation

```sh
systemctl status kryno-api caddy
systemctl list-timers --all 'kryno-*'
sudo systemctl start kryno-deploy
journalctl -u kryno-api -n 100 --no-pager
journalctl -u kryno-deploy -n 100 --no-pager
journalctl -t kryno-monitor -n 30 --no-pager
curl -fsS https://api.kryno.in/api/health
curl -fsS https://api.kryno.in/api/ready
sudo env NODE_EXTRA_CA_CERTS=/etc/kryno/supabase-ca.crt node /home/ubuntu/oci-deployment/check-runtime.mjs
```

The health monitor runs every minute. It restarts the API only after repeated process-liveness failure; dependency readiness failures generate a warning. The readiness route retains the application's three-second dependency timeout: one cold database connection timed out after reboot, and subsequent strict-TLS readiness checks passed at approximately 400 ms. Journal retention is bounded to 200 MB / 14 days. Caddy access logs rotate at 10 MB, retaining five files; URI, Authorization and Cookie fields are removed from its log. Keep existing Sentry alerting in use.

Persistent application files live under `/var/lib/kryno/storage`; production object storage remains R2. No paid backup service was added. Retain a private backup of configuration and SSH access outside the instance. OCI may reclaim idle Always Free instances. The public IP is retained across stop/start but can change when the VM/VNIC is replaced; update DNS after replacement. Review Cloudflare's IP ranges when updating the proxy configuration.

## Client and webhook cutover

The infrastructure is active independently of this PR. This PR changes the mobile production fallback URL for the next build. Existing installed Android/iOS binaries with a compiled Render URL keep using Render until rebuilt and released.

Set `EXPO_PUBLIC_KRYNO_API_URL=https://api.kryno.in` in the existing mobile build environment. Check older `EXPO_PUBLIC_KRYNO_BACKEND_URL` and `EXPO_PUBLIC_BACKEND_URL` settings for stale overrides. Existing production validation also requires the current Sentry DSN. Rebuild through the existing release process; validate login/refresh, messages, media uploads, notifications, calls and subscriptions against OCI before retiring Render.

The RevenueCat endpoint is `https://api.kryno.in/api/billing/revenuecat/webhook`. The route and existing webhook secret are deployed, but the provider dashboard's current delivery URL has not been inspected or changed. Update it when cutting clients over. Do not rotate the shared secret during this host migration. Existing Render delivery still writes to the same database while Render is retained for rollback.

Verified server checks: persistent key-only SSH after normal reboot; API boot autostart; process crash recovery; database verified TLS; Redis readiness; Firebase OAuth without sending notifications; public HTTPS via Cloudflare; WebSocket HTTP 101 upgrade at `/api/messages/ws`; successful GitHub polling deployment job; isolated build access; private runtime/admin ports. Authenticated end-to-end user flows require the client acceptance test above.

## References

- [OCI Always Free resources](https://docs.oracle.com/en-us/iaas/Content/FreeTier/freetier_topic-Always_Free_Resources.htm)
- [Caddy trusted proxies and client IPs](https://caddyserver.com/docs/caddyfile/options#trusted-proxies)
- [Cloudflare IPv4](https://www.cloudflare.com/ips-v4/) and [IPv6](https://www.cloudflare.com/ips-v6/) ranges
- [Cloudflare configuration rules](https://developers.cloudflare.com/rules/configuration-rules/settings/)

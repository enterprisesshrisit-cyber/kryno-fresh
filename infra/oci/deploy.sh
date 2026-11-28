#!/usr/bin/env bash
set -Eeuo pipefail
[[ $EUID == 0 ]] || { echo 'Run as root'; exit 1; }
exec 9>/run/kryno-deploy.lock
flock -n 9 || exit 0
source /usr/local/lib/kryno/release-switch.sh
REPO=https://github.com/enterprisesshrisit-cyber/kryno-fresh.git
MIRROR=/var/lib/kryno-build/repo.git
[[ -s /etc/kryno/environment.json && -f /etc/kryno/approved-revision ]] || { echo 'Deployment approval/configuration missing'; exit 1; }
[[ $(stat -c '%U:%a' /etc/kryno/approved-revision) == root:600 ]] || { echo 'Unsafe approval-file ownership/mode'; exit 1; }
read -r approved </etc/kryno/approved-revision
[[ "$approved" =~ ^[0-9a-f]{40}$ ]] || exit 2
if [[ ! -d "$MIRROR" ]]; then runuser -u kryno-build -- git clone --mirror "$REPO" "$MIRROR"; fi
runuser -u kryno-build -- git --git-dir="$MIRROR" fetch origin '+refs/heads/main:refs/heads/main'
revision=$(runuser -u kryno-build -- git --git-dir="$MIRROR" rev-parse refs/heads/main)
[[ "$revision" =~ ^[0-9a-f]{40}$ ]] || exit 2
previous=$(readlink -f /opt/kryno/current)
[[ "$previous" == /opt/kryno/releases/* && -d "$previous" ]] || exit 2
[[ "$previous" != "/opt/kryno/releases/$revision" ]] || { echo 'Current release unchanged'; exit 0; }
[[ "$revision" == "$approved" ]] || { echo "HELD: revision $revision has not been approved"; exit 0; }
old_revision=${previous##*/}
runuser -u kryno-build -- git --git-dir="$MIRROR" merge-base --is-ancestor "$old_revision" "$revision" || { echo 'Non-forward release held'; exit 3; }
# Automatic app activation cannot run the general database migration runner.
[[ -z $(runuser -u kryno-build -- git --git-dir="$MIRROR" diff --name-only "$old_revision" "$revision" -- backend/db backend/src/db/migrate.ts) ]] || { echo 'Database changes require separate migration approval'; exit 4; }
release=/opt/kryno/releases/$revision
builddir=/var/lib/kryno-build/build-$revision
staging=
cleanup() {
  if [[ -n "$staging" && "$staging" == /opt/kryno/releases/.staging-* && -d "$staging" ]]; then rm -rf -- "$staging"; fi
}
trap cleanup EXIT
if [[ ! -d "$release" ]]; then
  install -d -o kryno-build -g kryno-build -m 700 "$builddir"
  systemd-run --quiet --wait --pipe --collect --unit="kryno-build-$revision" --service-type=exec \
    --uid=kryno-build --gid=kryno-build -p NoNewPrivileges=yes -p ProtectSystem=strict \
    -p ProtectHome=yes -p PrivateTmp=yes -p "ReadWritePaths=$builddir" \
    -p MemoryMax=512M -p MemorySwapMax=768M -p CPUQuota=25% -p TasksMax=128 \
    -p RuntimeMaxSec=1200 -p KillMode=control-group \
    /bin/bash -c 'set -euo pipefail; git --git-dir="$1" archive "$2" backend | tar -x -C "$3"; cd "$3/backend"; export HOME="$3" npm_config_cache="$3/.npm" NODE_OPTIONS=--max-old-space-size=384 DATABASE_URL=postgresql://fixture@127.0.0.1:9/fixture APP_ENV=test APP_BASE_URL=https://fixture.invalid JWT_ISSUER=fixture JWT_AUDIENCE=fixture JWT_ACCESS_SECRET=01234567890123456789012345678901 JWT_REFRESH_SECRET=01234567890123456789012345678901; /usr/local/bin/npm ci --include=dev --no-audit --no-fund; /usr/local/bin/npm run build; /usr/local/bin/npm run test:smoke; /usr/local/bin/npm prune --omit=dev --no-audit --no-fund; /usr/local/bin/node --check dist/server.js' _ "$MIRROR" "$revision" "$builddir"
  staging=$(mktemp -d "/opt/kryno/releases/.staging-$revision-XXXXXX")
  cp -a --no-preserve=ownership "$builddir/backend" "$staging/"
  python3 - "$staging" <<'PY'
import os,pathlib,sys
root=pathlib.Path(sys.argv[1]).resolve()
for parent,dirs,files in os.walk(root,followlinks=False):
    for name in dirs+files:
        item=pathlib.Path(parent)/name
        if item.is_symlink() and (os.path.isabs(os.readlink(item)) or not item.resolve().is_relative_to(root)):
            raise SystemExit('Escaping build symlink rejected')
PY
  chown -R root:kryno "$staging"
  chmod -R g+rX,o-rwx "$staging"
  (cd "$staging"; find backend -type f -print0 | sort -z | xargs -0 sha256sum >.artifact-sha256)
  printf '%s\n' "$revision" >"$staging/.complete"
  chmod 640 "$staging/.artifact-sha256" "$staging/.complete"
  mv -T "$staging" "$release"
  staging=
fi
verify_release "$release" "$revision" || { echo 'Incomplete or altered cached release rejected'; exit 5; }
restart_api() { systemctl restart kryno-api; }
health_check() {
  for attempt in {1..20}; do
    if curl --fail --silent --max-time 5 http://127.0.0.1:8080/api/ready >/dev/null; then return 0; fi
    sleep 2
  done
  return 1
}
activate_release "$release" /opt/kryno/current
echo "Healthy approved deployment: $revision"

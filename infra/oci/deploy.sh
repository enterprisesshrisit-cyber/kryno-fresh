#!/usr/bin/env bash
set -euo pipefail
exec 9>/run/kryno-deploy.lock
flock -n 9 || exit 0
[[ -s /etc/kryno/environment.json ]] || { echo 'Environment not installed'; exit 1; }
REPO=https://github.com/enterprisesshrisit-cyber/kryno-fresh.git
MIRROR=/var/lib/kryno-build/repo.git
if [[ ! -d "$MIRROR" ]]; then runuser -u kryno-build -- git clone --mirror "$REPO" "$MIRROR"; fi
runuser -u kryno-build -- git --git-dir="$MIRROR" fetch origin '+refs/heads/main:refs/heads/main'
revision=$(runuser -u kryno-build -- git --git-dir="$MIRROR" rev-parse refs/heads/main)
[[ "$revision" =~ ^[0-9a-f]{40}$ ]] || exit 2
release=/opt/kryno/releases/$revision
previous=$(readlink -f /opt/kryno/current || true)
[[ "$previous" != "$release" ]] || exit 0
builddir=/var/lib/kryno-build/build-$revision
if [[ ! -d "$release" ]]; then
  install -d -o kryno-build -g kryno-build -m 700 "$builddir"
  runuser -u kryno-build -- bash -c 'set -euo pipefail; git --git-dir="$1" archive "$2" backend | tar -x -C "$3"; cd "$3/backend"; export NODE_OPTIONS=--max-old-space-size=512; /usr/local/bin/npm ci --include=dev --no-audit --no-fund; /usr/local/bin/npm run build; /usr/local/bin/npm prune --omit=dev --no-audit --no-fund' _ "$MIRROR" "$revision" "$builddir"
  install -d -o root -g kryno -m 750 "$release"
  cp -a --no-preserve=ownership "$builddir/backend" "$release/"
  chown -R root:kryno "$release"
  chmod -R g+rX,o-rwx "$release"
  [[ "$builddir" == /var/lib/kryno-build/build-* ]] && rm -rf -- "$builddir"
fi
ln -sfn "$release" /opt/kryno/current.next
mv -Tf /opt/kryno/current.next /opt/kryno/current
rollback() {
  echo 'Deployment failed; restoring the previous application release. Database migrations cannot be automatically reversed.'
  if [[ -n "$previous" && -d "$previous" ]]; then ln -sfn "$previous" /opt/kryno/current.next; mv -Tf /opt/kryno/current.next /opt/kryno/current; systemctl restart kryno-api; else systemctl stop kryno-api || true; fi
}
if ! systemctl start kryno-migrate.service; then rollback; exit 3; fi
systemctl restart kryno-api
for attempt in {1..30}; do
  if curl --fail --silent --max-time 5 http://127.0.0.1:8080/api/ready >/dev/null; then
    echo "Healthy deployment: $revision"
    # Keep the newest three immutable releases and the active rollback release.
    mapfile -t releases < <(find /opt/kryno/releases -mindepth 1 -maxdepth 1 -type d -printf '%T@ %f\n' | sort -nr | awk 'NR>3 {print $2}')
    for old in "${releases[@]}"; do
      [[ "$old" =~ ^[0-9a-f]{40}$ ]] || continue
      candidate=/opt/kryno/releases/$old
      [[ "$candidate" == "$previous" || "$candidate" == "$release" ]] || rm -rf -- "$candidate"
    done
    exit 0
  fi
  sleep 2
done
rollback
exit 4

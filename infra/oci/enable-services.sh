#!/usr/bin/env bash
set -euo pipefail
HOSTNAME=${1:?Pass the API DNS hostname}
[[ "$HOSTNAME" =~ ^[A-Za-z0-9.-]+$ ]] || exit 2
base=/home/ubuntu/oci-deployment
install -m 755 "$base/deploy.sh" /usr/local/sbin/kryno-deploy
install -d -o root -g root -m 755 /usr/local/lib/kryno
install -m 644 "$base/release-switch.sh" /usr/local/lib/kryno/release-switch.sh
sed "s/API_HOSTNAME/$HOSTNAME/g" "$base/Caddyfile" >/etc/caddy/Caddyfile
caddy fmt --overwrite /etc/caddy/Caddyfile
install -d -o caddy -g caddy -m 750 /var/log/caddy
touch /var/log/caddy/kryno-access.log
chown caddy:caddy /var/log/caddy/kryno-access.log
chmod 640 /var/log/caddy/kryno-access.log
runuser -u caddy -- caddy validate --config /etc/caddy/Caddyfile
systemctl reload caddy
systemctl enable --now kryno-api.service kryno-deploy.timer kryno-monitor.timer
systemctl start kryno-monitor.service
systemd-analyze verify /etc/systemd/system/kryno-api.service /etc/systemd/system/kryno-migrate.service /etc/systemd/system/kryno-deploy.service /etc/systemd/system/kryno-deploy.timer /etc/systemd/system/kryno-monitor.service /etc/systemd/system/kryno-monitor.timer
echo 'Application, auto-deploy timer and monitor enabled.'

#!/usr/bin/env bash
set -euo pipefail
[[ $EUID == 0 ]] || { echo 'Run with sudo'; exit 1; }
ADMIN_CIDR=${1:?Pass the approved SSH administrator IPv4 CIDR}
[[ "$ADMIN_CIDR" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/32$ ]] || exit 2
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq ca-certificates curl git xz-utils build-essential python3 gnupg debian-keyring debian-archive-keyring apt-transport-https fail2ban unattended-upgrades iptables-persistent
if ! swapon --show=NAME --noheadings | grep -q '^/swapfile$'; then
  if [[ ! -f /swapfile ]]; then fallocate -l 2G /swapfile; chmod 600 /swapfile; mkswap /swapfile; fi
  swapon /swapfile
  grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi
case $(uname -m) in aarch64) NODE_ARCH=arm64; NODE_SHA=2babb9eb5264860d540849f4b064a6fbdebcdc323657d9d382ce23d313fd5e09;; x86_64) NODE_ARCH=x64; NODE_SHA=cdeb8670a0c81f51b4dc4ac61919f9b1ad917b304bf8221eb939570663d240f8;; *) exit 3;; esac
NODE_FILE=node-v22.23.5-linux-${NODE_ARCH}.tar.xz
tmpdir=$(mktemp -d)
trap 'rm -rf -- "$tmpdir"' EXIT
curl -fLsS --proto '=https' --tlsv1.2 "https://nodejs.org/dist/v22.23.5/$NODE_FILE" -o "$tmpdir/$NODE_FILE"
echo "$NODE_SHA  $tmpdir/$NODE_FILE" | sha256sum -c -
tar -xJf "$tmpdir/$NODE_FILE" -C /usr/local --strip-components=1 --no-same-owner
curl -fLsS https://dl.cloudsmith.io/public/caddy/stable/gpg.key | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
curl -fLsS https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt -o /etc/apt/sources.list.d/caddy-stable.list
chmod 644 /usr/share/keyrings/caddy-stable-archive-keyring.gpg /etc/apt/sources.list.d/caddy-stable.list
apt-get update -qq
apt-get install -y -qq caddy
id kryno-build >/dev/null 2>&1 || useradd --system --create-home --home-dir /var/lib/kryno-build --shell /usr/sbin/nologin kryno-build
id kryno >/dev/null 2>&1 || useradd --system --create-home --home-dir /var/lib/kryno --shell /usr/sbin/nologin kryno
install -d -o root -g kryno -m 750 /etc/kryno /opt/kryno /opt/kryno/releases
install -d -o kryno -g kryno -m 750 /var/lib/kryno/storage
install -d -m 755 /etc/ssh/sshd_config.d /etc/systemd/journald.conf.d
cat >/etc/ssh/sshd_config.d/00-kryno.conf <<'EOF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
PubkeyAuthentication yes
MaxAuthTries 3
X11Forwarding no
AllowAgentForwarding no
EOF
sshd -t
systemctl reload ssh
cat >/etc/systemd/journald.conf.d/kryno.conf <<'EOF'
[Journal]
Storage=persistent
SystemMaxUse=200M
RuntimeMaxUse=32M
MaxRetentionSec=14day
EOF
systemctl restart systemd-journald
cat >/etc/fail2ban/jail.d/kryno.local <<'EOF'
[sshd]
enabled = true
backend = systemd
maxretry = 5
bantime = 1h
findtime = 10m
EOF
systemctl enable --now fail2ban
iptables -N KRYNO_INPUT 2>/dev/null || true
iptables -F KRYNO_INPUT
iptables -A KRYNO_INPUT -i lo -j ACCEPT
iptables -A KRYNO_INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
# Restrict SSH source addresses in the OCI security list. Duplicating a dynamic
# home IP in Linux caused lockout after the ISP changed it.
iptables -A KRYNO_INPUT -p tcp --dport 22 -j ACCEPT
iptables -A KRYNO_INPUT -p tcp -m multiport --dports 80,443 -j ACCEPT
iptables -A KRYNO_INPUT -p tcp --dport 8080 -j DROP
iptables -A KRYNO_INPUT -j RETURN
iptables -C INPUT -j KRYNO_INPUT 2>/dev/null || iptables -I INPUT 1 -j KRYNO_INPUT
netfilter-persistent save
systemctl enable unattended-upgrades
echo 'Bootstrap complete. Key-only SSH, bounded logs, swap, Node and Caddy installed.'

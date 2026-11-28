#!/usr/bin/env bash
set -euo pipefail
[[ $EUID == 0 ]] || exit 1
# Public clients enter through Cloudflare; direct-origin WAF bypass is denied.
# Official https://www.cloudflare.com/ips-v4/ ranges verified 2026-11-28.
iptables -N KRYNO_WEB 2>/dev/null || true
iptables -F KRYNO_WEB
for range in 173.245.48.0/20 103.21.244.0/22 103.22.200.0/22 103.31.4.0/22 141.101.64.0/18 108.162.192.0/18 190.93.240.0/20 188.114.96.0/20 197.234.240.0/22 198.41.128.0/17 162.158.0.0/15 104.16.0.0/13 104.24.0.0/14 172.64.0.0/13 131.0.72.0/22; do
  iptables -A KRYNO_WEB -s "$range" -j ACCEPT
done
iptables -A KRYNO_WEB -j DROP
iptables -C KRYNO_INPUT -p tcp -m multiport --dports 80,443 -j KRYNO_WEB 2>/dev/null || iptables -I KRYNO_INPUT 4 -p tcp -m multiport --dports 80,443 -j KRYNO_WEB
if iptables -C KRYNO_INPUT -p tcp -m multiport --dports 80,443 -j ACCEPT 2>/dev/null; then
  iptables -D KRYNO_INPUT -p tcp -m multiport --dports 80,443 -j ACCEPT
fi
netfilter-persistent save
echo 'Origin web ingress limited to Cloudflare. SSH rules were preserved.'

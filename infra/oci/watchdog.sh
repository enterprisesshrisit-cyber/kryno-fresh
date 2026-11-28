#!/usr/bin/env bash
set -euo pipefail
if ! systemctl is-active --quiet kryno-deploy; then
  if ! curl --fail --silent --max-time 5 --retry 2 --retry-delay 3 http://127.0.0.1:8080/api/health >/dev/null; then
    logger -t kryno-monitor 'Liveness failed after retries; restarting API'
    systemctl restart kryno-api
  fi
  if ! curl --fail --silent --max-time 6 --retry 1 --retry-delay 2 http://127.0.0.1:8080/api/ready >/dev/null; then
    logger -p daemon.warning -t kryno-monitor 'Readiness failed after retry; check database and Redis. Process was not restarted for a dependency failure.'
  fi
fi
usage=$(df -P / | awk 'NR==2 {gsub(/%/,"",$5); print $5}')
(( usage < 85 )) || logger -p daemon.warning -t kryno-monitor "Root filesystem at ${usage}%"

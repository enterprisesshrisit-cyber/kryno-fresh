#!/usr/bin/env bash
set -euo pipefail
base=$(cd -- "$(dirname -- "$0")" && pwd)
source "$base/release-switch.sh"
sandbox=$(mktemp -d /tmp/kryno-release-check-XXXXXX)
trap '[[ "$sandbox" == /tmp/kryno-release-check-* ]] && rm -rf -- "$sandbox"' EXIT
mkdir "$sandbox/old" "$sandbox/new"
current="$sandbox/current"
reset_link() { ln -sfn "$sandbox/old" "$current"; }
pass() { printf 'PASS %s\n' "$1"; }
reset_link
restart_api() { [[ $(readlink -f "$current") == "$sandbox/old" ]]; }
health_check() { return 0; }
if activate_release "$sandbox/new" "$current"; then exit 1; fi
[[ $(readlink -f "$current") == "$sandbox/old" ]]; pass restart_failure_restores_healthy_release
reset_link
restart_api() { return 0; }
health_check() { [[ $(readlink -f "$current") == "$sandbox/old" ]]; }
if activate_release "$sandbox/new" "$current"; then exit 1; fi
[[ $(readlink -f "$current") == "$sandbox/old" ]]; pass readiness_failure_restores_healthy_release
reset_link
restart_api() { return 0; }
health_check() { return 0; }
activate_release "$sandbox/new" "$current"
[[ $(readlink -f "$current") == "$sandbox/new" ]]; pass healthy_candidate_promotes
reset_link
if activate_release "$sandbox/missing" "$current"; then exit 1; fi
[[ $(readlink -f "$current") == "$sandbox/old" ]]; pass missing_candidate_preserves_healthy_release
if verify_release "$sandbox/new" candidate; then exit 1; fi
pass incomplete_release_rejected
printf 'candidate\n' >"$sandbox/new/.complete"
printf 'healthy artifact\n' >"$sandbox/new/server.js"
(cd "$sandbox/new"; sha256sum server.js >.artifact-sha256)
verify_release "$sandbox/new" candidate; pass complete_artifact_accepted
printf 'altered\n' >>"$sandbox/new/server.js"
if verify_release "$sandbox/new" candidate 2>/dev/null; then exit 1; fi
pass altered_artifact_rejected
reset_link
health_check() { if [[ $(readlink -f "$current") == "$sandbox/new" ]]; then kill -TERM "$BASHPID"; else return 0; fi; }
if activate_release "$sandbox/new" "$current"; then exit 1; fi
[[ $(readlink -f "$current") == "$sandbox/old" ]]; pass termination_restores_healthy_release
echo 'No production symlink, service, database or HTTP endpoint was used by this rehearsal.'

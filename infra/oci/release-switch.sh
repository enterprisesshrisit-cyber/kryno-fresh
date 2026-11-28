#!/usr/bin/env bash
# A subshell owns the rollback trap, including explicit restart/health failures.
verify_release() {
  local release=$1 revision=$2
  [[ -f "$release/.complete" && $(cat "$release/.complete") == "$revision" ]] || return 1
  (cd "$release"; sha256sum --check --quiet .artifact-sha256) || return 1
}

activate_release() (
  set -Eeuo pipefail
  local candidate=$1 current=$2 previous switched=0
  previous=$(readlink -f "$current") || exit 1
  [[ -d "$previous" && -d "$candidate" ]] || exit 1
  rollback_on_exit() {
    local code=$?
    trap - EXIT TERM INT
    if (( code != 0 && switched )); then
      echo 'Activation failed; restoring the previous application release.' >&2
      ln -sfn "$previous" "$current.next" && mv -Tf "$current.next" "$current" || {
        echo 'CRITICAL: restoring the release link failed.' >&2; exit 90;
      }
      restart_api || { echo 'CRITICAL: previous API restart failed.' >&2; exit 91; }
      health_check || { echo 'Previous release restored; readiness still failing.' >&2; exit 92; }
    fi
    exit "$code"
  }
  trap rollback_on_exit EXIT
  trap 'exit 143' TERM
  trap 'exit 130' INT
  ln -sfn "$candidate" "$current.next" || exit 1
  mv -Tf "$current.next" "$current" || exit 1
  switched=1
  restart_api || exit 1
  health_check || exit 1
  switched=0
)

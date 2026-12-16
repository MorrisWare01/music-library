#!/usr/bin/env bash
# Copy the primary checkout's untracked root .env into this worktree.
# Intended as Orca scripts.setup (see orca.yaml). Safe to re-run.
#
# Env (set by Orca when available):
#   ORCA_ROOT_PATH       primary / main checkout
#   ORCA_WORKTREE_PATH   this worktree (defaults to cwd)
# Fallbacks without Orca: git common-dir → primary worktree, cwd → target.
set -euo pipefail

umask 077

log() {
  printf '%s\n' "$*" >&2
}

die() {
  log "orca-copy-local-env: $*"
  exit 1
}

is_dir() {
  [[ -d "$1" ]]
}

resolve_target() {
  local target="${ORCA_WORKTREE_PATH:-}"
  if [[ -n "$target" ]]; then
    printf '%s\n' "$target"
    return
  fi
  pwd -P
}

# Prefer Orca's primary checkout; otherwise Git's main worktree from common dir.
resolve_source_root() {
  local root="${ORCA_ROOT_PATH:-${CONDUCTOR_ROOT_PATH:-${GHOSTX_ROOT_PATH:-}}}"
  if [[ -n "$root" ]] && is_dir "$root"; then
    printf '%s\n' "$root"
    return
  fi

  local common
  common="$(git rev-parse --git-common-dir 2>/dev/null || true)"
  if [[ -z "$common" ]]; then
    return 1
  fi
  if [[ "$common" != /* ]]; then
    common="$(pwd -P)/$common"
  fi
  # Bare-ish layout: <primary>/.git  or  <primary>/.git/worktrees/<name>
  local primary
  primary="$(cd "$(dirname "$common")" && pwd -P)"
  if is_dir "$primary"; then
    printf '%s\n' "$primary"
    return
  fi
  return 1
}

copy_env_file() {
  local src="$1"
  local dest="$2"

  # Fast path: already present (including symlink). Final publish below still refuses overwrite.
  if [[ -e "$dest" || -L "$dest" ]]; then
    log "orca-copy-local-env: skip existing $dest (will not overwrite)"
    return 0
  fi

  if [[ ! -f "$src" ]]; then
    log "orca-copy-local-env: source .env not found at $src"
    log "orca-copy-local-env: create one on the primary checkout (from .env.example), then re-run:"
    log "  bash scripts/orca-copy-local-env.sh"
    return 2
  fi

  if [[ -L "$src" ]]; then
    die "refusing to copy symlink source $src (use a regular file on the primary checkout)"
  fi

  # Independent regular file — never ln -s — so worktree edits cannot touch primary.
  # Publish with same-directory hardlink (no -f): fails if dest appeared after the check
  # (concurrent agent/process), so we never clobber. mktemp keeps tmp on the same FS as dest.
  local tmp
  tmp="$(mktemp "${dest}.tmp.XXXXXX")"
  # shellcheck disable=SC2064
  trap "rm -f -- '$tmp'" RETURN
  cp -f "$src" "$tmp"
  chmod 600 "$tmp" 2>/dev/null || true
  if ln "$tmp" "$dest" 2>/dev/null; then
    rm -f -- "$tmp"
    trap - RETURN
    chmod 600 "$dest" 2>/dev/null || true
    log "orca-copy-local-env: copied .env -> $dest (mode $(stat -c '%a' "$dest" 2>/dev/null || echo '?'))"
    return 0
  fi

  rm -f -- "$tmp"
  trap - RETURN
  if [[ -e "$dest" || -L "$dest" ]]; then
    log "orca-copy-local-env: skip existing $dest (will not overwrite; lost race or concurrent create)"
    return 0
  fi
  die "failed to publish $dest without overwrite"
}

main() {
  local target source_root src dest
  target="$(resolve_target)"
  is_dir "$target" || die "target worktree is not a directory: $target"

  if ! source_root="$(resolve_source_root)"; then
    log "orca-copy-local-env: could not discover primary checkout"
    log "orca-copy-local-env: set ORCA_ROOT_PATH or run from a git worktree linked to the main checkout"
    exit 1
  fi

  # Only the primary checkout's repo-root .env is copied.
  src="${source_root}/.env"
  dest="${target}/.env"

  if [[ "$(cd "$source_root" && pwd -P)" == "$(cd "$target" && pwd -P)" ]]; then
    log "orca-copy-local-env: target is the primary checkout; nothing to copy"
    exit 0
  fi

  local rc=0
  copy_env_file "$src" "$dest" || rc=$?
  if [[ "$rc" -eq 2 ]]; then
    exit 1
  fi
  exit "$rc"
}

main "$@"

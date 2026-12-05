#!/usr/bin/env bash
# (§ F2/F3 Phase 1, iteration 3) harden_secrets_dir(): the ONE place restore.sh, recover.sh and install.sh
# set secret-file ownership/modes. Gateway-written private secrets (hub_identity, hub_credential,
# mobile_authorizations) are owned by the gateway user at 0600; root-minted shared secrets stay
# root:<group> 0640 (the unprivileged gateway reads them). Only REGULAR files are ever touched —
# the gateway user holds an ACL write grant on the directory, so it can plant a symlink there, and a
# glob `chmod 0640 "$DIR"/*` run by root would follow it onto an arbitrary file.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL  $1 — $2"; }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected '$3', got '$2'"; fi; }
mode_of() { stat -c '%a' "$1"; }

SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
export SUPREME_SECRETS_DIR="${SCRATCH}/secrets"
export SUPREME_APP_DIR="${SCRATCH}/app" SUPREME_CONFIG_DIR="${SCRATCH}/etc" SUPREME_DATA_DIR="${SCRATCH}/data" SUPREME_BACKUP_DIR="${SCRATCH}/bak"
export SUPREME_USER="gw-user" SUPREME_GROUP="gw-group"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
set -uo pipefail

# The directory/ACL policy needs REAL accounts and has its own real-filesystem tests (tests/secrets-acl.test.sh). Here the
# per-file logic is under test with invented accounts, so record the policy call instead of performing it.
POLICY_CALLS=0; apply_secrets_dir_policy() { POLICY_CALLS=$((POLICY_CALLS + 1)); POLICY_ARGS="$*"; return 0; }
# The test accounts do not exist: record chown instead of performing it (modes are real).
CHOWN_LOG="${SCRATCH}/chown.log"; : > "$CHOWN_LOG"
chown() { echo "$1 $(readlink -f "$2")" >> "$CHOWN_LOG"; }

echo "=== harden_secrets_dir() ==="
if ! declare -F harden_secrets_dir >/dev/null; then
  fail "harden_secrets_dir is defined in lib/common.sh" "function not found"
else
  victim="${SCRATCH}/victim"; echo "not-a-secret" > "$victim"; chmod 0644 "$victim"
  mkdir -p "$SUPREME_SECRETS_DIR"; chmod 0777 "$SUPREME_SECRETS_DIR"
  for f in hub_identity hub_credential mobile_authorizations hub_identity_anchor token-secret postgres-password driver_secret_encryption_key brand_new_secret; do
    echo "x" > "${SUPREME_SECRETS_DIR}/$f"; chmod 0644 "${SUPREME_SECRETS_DIR}/$f"
  done
  harden_secrets_dir "$SUPREME_SECRETS_DIR" >/dev/null 2>&1
  rc=$?

  assert_eq "returns success when every entry is a regular file" "$rc" "0"
  assert_eq "the directory policy is applied through apply_secrets_dir_policy (never a bare chmod)" "$POLICY_CALLS" "1"
  case "$POLICY_ARGS" in "$SUPREME_SECRETS_DIR"*) pass "...for the directory being hardened" ;; *) fail "...for the directory being hardened" "args: $POLICY_ARGS" ;; esac
  for f in hub_identity hub_credential mobile_authorizations hub_identity_anchor; do
    assert_eq "$f (gateway-written, private) is 0600" "$(mode_of "${SUPREME_SECRETS_DIR}/$f")" "600"
  done
  for f in token-secret postgres-password driver_secret_encryption_key brand_new_secret; do
    assert_eq "$f (root-minted / unknown) is 0640, never looser" "$(mode_of "${SUPREME_SECRETS_DIR}/$f")" "640"
  done
  grep -q "^gw-user:gw-group ${SUPREME_SECRETS_DIR}/hub_identity$" "$CHOWN_LOG" \
    && pass "hub_identity is handed to the gateway user (otherwise a root-owned 0600 file would lock the gateway out)" \
    || fail "hub_identity is handed to the gateway user" "chown log: $(tr '\n' ';' < "$CHOWN_LOG")"
  grep -q "^root:gw-group ${SUPREME_SECRETS_DIR}/token-secret$" "$CHOWN_LOG" \
    && pass "token-secret stays root:<group>" || fail "token-secret stays root:<group>" "chown log: $(tr '\n' ';' < "$CHOWN_LOG")"

  # Abandoned/in-flight temp files of a PRIVATE secret hold a copy of the key: they get the private policy
  # (owned by the gateway account, 0600) — never the group-readable root:group 0640 an unknown name gets.
  : > "$CHOWN_LOG"
  echo "abandoned-key-copy" > "${SUPREME_SECRETS_DIR}/hub_identity.tmp-4242-lq3x9k-a1b2c3"; chmod 0644 "${SUPREME_SECRETS_DIR}/hub_identity.tmp-4242-lq3x9k-a1b2c3"
  echo "x" > "${SUPREME_SECRETS_DIR}/token-secret.tmp-4242-lq3x9k"; chmod 0644 "${SUPREME_SECRETS_DIR}/token-secret.tmp-4242-lq3x9k"
  harden_secrets_dir "$SUPREME_SECRETS_DIR" >/dev/null 2>&1
  assert_eq "a temp copy of hub_identity is 0600, not group-readable" "$(mode_of "${SUPREME_SECRETS_DIR}/hub_identity.tmp-4242-lq3x9k-a1b2c3")" "600"
  grep -q "^gw-user:gw-group .*hub_identity.tmp-4242" "$CHOWN_LOG" && pass "a temp copy of hub_identity belongs to the gateway account" || fail "a temp copy of hub_identity belongs to the gateway account" "chown log: $(tr '\n' ';' < "$CHOWN_LOG")"
  assert_eq "a temp copy of a shared secret follows the shared policy (0640)" "$(mode_of "${SUPREME_SECRETS_DIR}/token-secret.tmp-4242-lq3x9k")" "640"
  rm -f "${SUPREME_SECRETS_DIR}"/*.tmp-*

  # Idempotent.
  harden_secrets_dir "$SUPREME_SECRETS_DIR" >/dev/null 2>&1
  assert_eq "running it twice changes nothing (hub_identity)" "$(mode_of "${SUPREME_SECRETS_DIR}/hub_identity")" "600"
  assert_eq "running it twice changes nothing (token-secret)" "$(mode_of "${SUPREME_SECRETS_DIR}/token-secret")" "640"

  # A symlink planted by the gateway user must never carry root's chmod/chown onto its target.
  : > "$CHOWN_LOG"
  rm -f "${SUPREME_SECRETS_DIR}/hub_identity" "${SUPREME_SECRETS_DIR}/token-secret"
  ln -s "$victim" "${SUPREME_SECRETS_DIR}/hub_identity"
  ln -s "$victim" "${SUPREME_SECRETS_DIR}/token-secret"
  mkdir "${SUPREME_SECRETS_DIR}/a_directory"; chmod 0777 "${SUPREME_SECRETS_DIR}/a_directory"
  harden_secrets_dir "$SUPREME_SECRETS_DIR" >/dev/null 2>&1
  rc=$?
  assert_eq "a symlink target is NOT chmod'ed (victim stays 0644)" "$(mode_of "$victim")" "644"
  grep -q "$victim" "$CHOWN_LOG" && fail "a symlink target is NOT chown'ed" "chown reached the victim" || pass "a symlink target is NOT chown'ed"
  [ -L "${SUPREME_SECRETS_DIR}/hub_identity" ] && pass "the symlink itself is left in place for a human to look at" || fail "the symlink is left in place" "it was replaced"
  assert_eq "a subdirectory is not touched" "$(mode_of "${SUPREME_SECRETS_DIR}/a_directory")" "777"
  assert_eq "stray non-regular entries are reported with return code 2 (warn; not a hard failure)" "$rc" "2"

  # A real chown failure is a hard failure (code 1), distinct from stray entries (code 2).
  rm -rf "${SUPREME_SECRETS_DIR}/a_directory" "${SUPREME_SECRETS_DIR}/hub_identity" "${SUPREME_SECRETS_DIR}/token-secret"
  echo x > "${SUPREME_SECRETS_DIR}/hub_identity"
  chown() { return 1; }
  harden_secrets_dir "$SUPREME_SECRETS_DIR" >/dev/null 2>&1
  assert_eq "a failed chown/chmod is a hard failure (return code 1)" "$?" "1"
  chown() { echo "$1 $(readlink -f "$2")" >> "$CHOWN_LOG"; }

  # A missing directory is not an error (nothing to harden on a fresh machine).
  harden_secrets_dir "${SCRATCH}/not-there" >/dev/null 2>&1 && pass "a missing directory is a no-op success" || fail "a missing directory is a no-op success" "returned non-zero"
fi

echo "=== adversarial: the gateway user swaps the entry while root is securing it ==="
# The gateway account can create/replace entries in this directory. _SUPREME_HARDEN_TEST_HOOK (test-only seam)
# is called at the two points of the check-then-act window; each test swaps the entry there.
if declare -F harden_secrets_dir >/dev/null; then
  race_dir="${SCRATCH}/race"; victim2="${SCRATCH}/victim2"
  setup_race() { rm -rf "$race_dir"; mkdir -p "$race_dir"; chmod 0777 "$race_dir"; echo secret > "${race_dir}/hub_identity"; chmod 0666 "${race_dir}/hub_identity"
                 echo precious > "$victim2"; chmod 0644 "$victim2"; : > "$CHOWN_LOG"; HOOK_CALLS=0; }

  swap_to_symlink() { HOOK_CALLS=$((HOOK_CALLS + 1)); rm -f "$2"; ln -s "$victim2" "$2"; }
  swap_to_regular() { HOOK_CALLS=$((HOOK_CALLS + 1)); rm -f "$2"; echo planted > "$2"; chmod 0666 "$2"; }

  # 1. swapped to a symlink BETWEEN open and verification
  setup_race
  _SUPREME_HARDEN_TEST_HOOK=_hook1; _hook1() { [ "$1" = after-open ] && swap_to_symlink "$@"; }
  harden_secrets_dir "$race_dir" >/dev/null 2>&1; rc=$?
  [ "$HOOK_CALLS" -ge 1 ] && pass "the race seam was exercised (swap to symlink after open)" || fail "the race seam was exercised (swap to symlink after open)" "hook never called — the implementation has no check-then-act seam"
  assert_eq "symlink swapped in after open: victim NOT chmod'ed" "$(mode_of "$victim2")" "644"
  grep -q "victim2" "$CHOWN_LOG" && fail "symlink swapped in after open: victim NOT chown'ed" "chown reached the victim" || pass "symlink swapped in after open: victim NOT chown'ed"
  assert_eq "the swap is reported as a hard failure (rc 1), not ignored" "$rc" "1"

  # 2. replaced by a DIFFERENT regular file between open and verification
  setup_race
  _hook2() { [ "$1" = after-open ] && swap_to_regular "$@"; }; _SUPREME_HARDEN_TEST_HOOK=_hook2
  harden_secrets_dir "$race_dir" >/dev/null 2>&1; rc=$?
  assert_eq "a different file swapped in after open is left alone (stays 0666)" "$(mode_of "${race_dir}/hub_identity")" "666"
  assert_eq "...and reported (rc 1)" "$rc" "1"

  # 3. swapped AFTER verification, before the chown/chmod: the operation must hit the inode we verified
  setup_race
  _hook3() { [ "$1" = after-verify ] && swap_to_symlink "$@"; }; _SUPREME_HARDEN_TEST_HOOK=_hook3
  harden_secrets_dir "$race_dir" >/dev/null 2>&1
  [ "$HOOK_CALLS" -ge 1 ] && pass "the race seam was exercised (swap to symlink after verify)" || fail "the race seam was exercised (swap to symlink after verify)" "hook never called"
  assert_eq "symlink swapped in AFTER verification: victim still NOT chmod'ed (acts on the held inode)" "$(mode_of "$victim2")" "644"
  grep -q "victim2" "$CHOWN_LOG" && fail "swapped after verify: victim NOT chown'ed" "chown reached the victim" || pass "swapped after verify: victim NOT chown'ed"
  unset _SUPREME_HARDEN_TEST_HOOK

  # 3b. swapped to a symlink BEFORE the open (after enumeration): the open follows it onto the victim, so only a
  # NON-dereferencing look at the path (stat without -L) can tell the entry is not the file we hold.
  setup_race
  _hook3b() { [ "$1" = before-open ] && swap_to_symlink "$@"; }; _SUPREME_HARDEN_TEST_HOOK=_hook3b
  harden_secrets_dir "$race_dir" >/dev/null 2>&1; rc=$?
  [ "$HOOK_CALLS" -ge 1 ] && pass "the race seam was exercised (swap to symlink BEFORE open)" || fail "the race seam was exercised (swap to symlink BEFORE open)" "hook never called"
  assert_eq "symlink swapped in BEFORE open: the victim it points at is NOT chmod'ed" "$(mode_of "$victim2")" "644"
  grep -q "victim2" "$CHOWN_LOG" && fail "symlink swapped in BEFORE open: victim NOT chown'ed" "chown reached the victim" || pass "symlink swapped in BEFORE open: victim NOT chown'ed"
  assert_eq "...and reported (rc 1)" "$rc" "1"
  unset _SUPREME_HARDEN_TEST_HOOK

  # 3c. diagnostics must survive: a redirect on the open must not leak into the rest of the script
  setup_race
  errf="${SCRATCH}/err.txt"; : > "$errf"
  ( _harden_one_file "${race_dir}/hub_identity" "root:${SUPREME_GROUP}" 0640 >/dev/null; log_warn "PROBE-AFTER-HARDEN" ) 2> "$errf"
  grep -q "PROBE-AFTER-HARDEN" "$errf" && pass "stderr is not redirected for the rest of the shell after securing a file" || fail "stderr is not redirected for the rest of the shell after securing a file" "later warnings were swallowed"

  # 3d. works from inside a subshell (the fd lives in THAT process, not in \$\$)
  setup_race
  ( _harden_one_file "${race_dir}/hub_identity" "root:${SUPREME_GROUP}" 0640 >/dev/null 2>&1 )
  assert_eq "securing a file from inside a subshell still works" "$(mode_of "${race_dir}/hub_identity")" "640"

  # 3e. The test seam must not be an environment-controlled code-execution primitive in a ROOT script: the variable may name a
  # shell FUNCTION that already exists in the shell, never an executable file or a command.
  setup_race; evil="$SCRATCH/evil-hook.sh"; printf '#!/bin/bash\ntouch "%s/PWNED"\n' "$SCRATCH" > "$evil"; chmod +x "$evil"
  _SUPREME_HARDEN_TEST_HOOK="$evil" harden_secrets_dir "$race_dir" >/dev/null 2>&1
  [ ! -e "$SCRATCH/PWNED" ] && pass "an executable named by the hook variable is NEVER run by the root script" || fail "an executable named by the hook variable is never run" "the script executed it"
  _SUPREME_HARDEN_TEST_HOOK="touch $SCRATCH/PWNED2" harden_secrets_dir "$race_dir" >/dev/null 2>&1
  [ ! -e "$SCRATCH/PWNED2" ] && pass "a command line in the hook variable is NEVER run" || fail "a command line in the hook variable is never run" "the script executed it"
  _SUPREME_HARDEN_TEST_HOOK="/bin/touch" harden_secrets_dir "$race_dir" >/dev/null 2>&1; pass "a path to a system binary is ignored (no crash)"
  unset _SUPREME_HARDEN_TEST_HOOK

  # 4. a FIFO planted at the path must not hang root
  setup_race; rm -f "${race_dir}/hub_identity"; mkfifo "${race_dir}/hub_identity"
  ( harden_secrets_dir "$race_dir" >/dev/null 2>&1 ) & pid=$!
  waited=0; while kill -0 "$pid" 2>/dev/null && [ "$waited" -lt 50 ]; do sleep 0.1; waited=$((waited + 1)); done
  if kill -0 "$pid" 2>/dev/null; then kill -9 "$pid" 2>/dev/null; fail "a FIFO at the secret path does not hang the script" "still running after 5s"; else pass "a FIFO at the secret path does not hang the script"; fi

  # 4b. a FIFO swapped in AFTER enumeration reaches the per-file function directly: O_RDWR open must not block root
  setup_race; rm -f "${race_dir}/hub_identity"; mkfifo "${race_dir}/hub_identity"
  ( _harden_one_file "${race_dir}/hub_identity" "root:${SUPREME_GROUP}" 0640 >/dev/null 2>&1 ) & pid=$!
  waited=0; while kill -0 "$pid" 2>/dev/null && [ "$waited" -lt 50 ]; do sleep 0.1; waited=$((waited + 1)); done
  if kill -0 "$pid" 2>/dev/null; then kill -9 "$pid" 2>/dev/null; fail "a FIFO swapped in after enumeration does not hang root" "still running after 5s"; else pass "a FIFO swapped in after enumeration does not hang root"; fi
  assert_eq "...and its mode is left alone" "$(mode_of "${race_dir}/hub_identity")" "644"

  # 5. a directory at the path
  setup_race; rm -f "${race_dir}/hub_identity"; mkdir "${race_dir}/hub_identity"; chmod 0777 "${race_dir}/hub_identity"
  harden_secrets_dir "$race_dir" >/dev/null 2>&1
  assert_eq "a directory at the secret path is left alone" "$(mode_of "${race_dir}/hub_identity")" "777"

  # 6. no /proc: fail closed, never fall back to path-based chmod
  setup_race
  _proc_off() { return 1; }
  ( _SUPREME_HARDEN_PROC_ROOT="${SCRATCH}/no-proc"; harden_secrets_dir "$race_dir" >/dev/null 2>&1 ); rc=$?
  assert_eq "without a usable /proc the function fails closed (rc 1)" "$rc" "1"
  assert_eq "...and has not touched the file by path" "$(mode_of "${race_dir}/hub_identity")" "666"
fi

echo "=== the three call sites use it (no blanket glob chmod left) ==="
for script in restore.sh recover.sh install.sh; do
  if grep -n 'chmod 0640 "[^"]*[Ss][Ee][Cc][Rr][Ee][Tt][Ss][^"]*"/\*' "${SCRIPT_DIR}/${script}" >/dev/null 2>&1; then
    fail "${script} has no blanket 'chmod 0640 .../secrets/*'" "$(grep -n 'chmod 0640 "[^"]*[Ss][Ee][Cc][Rr][Ee][Tt][Ss][^"]*"/\*' "${SCRIPT_DIR}/${script}" | head -1)"
  else
    pass "${script} has no blanket 'chmod 0640 .../secrets/*'"
  fi
  grep -q "harden_secrets_dir" "${SCRIPT_DIR}/${script}" && pass "${script} calls harden_secrets_dir" || fail "${script} calls harden_secrets_dir" "not referenced"
done

echo "=== backup archive is private from creation (it contains the Hub identity key) ==="
if grep -nE '^[[:space:]]*\([[:space:]]*umask 077;[[:space:]]*tar -czf "\$archive"' "${SCRIPT_DIR}/backup.sh" >/dev/null; then
  pass "backup.sh creates the archive under umask 077 (no world-readable window before the chmod)"
else
  fail "backup.sh creates the archive under umask 077" "tar runs under the caller's umask: the archive is 0644 until the later chmod"
fi

echo ""
echo "Passed: ${PASS}   Failed: ${FAIL}"
[ "$FAIL" -eq 0 ]

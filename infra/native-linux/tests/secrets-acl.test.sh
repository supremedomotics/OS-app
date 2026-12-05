#!/usr/bin/env bash
# (§ F2/F3 Phase 1, iteration 4) ACL correctness of the secrets directory — on a REAL filesystem with REAL POSIX ACLs
# and the REAL `nobody` account standing in for the gateway user (no mocked chown/setfacl, no fake users).
#
# The defect this guards: the live Hub had `user:supreme:rwx  #effective:r-x` / `mask::r-x`. chmod on a directory that
# carries an ACL rewrites the ACL MASK, so any `chmod 0750 "$SECRETS"` silently stripped the gateway's write access;
# only install/restore/recover re-granted it. The audit grepped for the `user:supreme:rwx` line and ignored #effective.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

PASS=0; FAIL=0; SKIP=0
pass() { PASS=$((PASS+1)); echo "  PASS  $1"; }
fail() { FAIL=$((FAIL+1)); echo "  FAIL  $1 — $2"; }
eq()   { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "expected '$3', got '$2'"; fi; }

if [ "$(id -u)" -ne 0 ] || ! command -v setfacl >/dev/null 2>&1 || ! command -v getfacl >/dev/null 2>&1 \
   || ! command -v runuser >/dev/null 2>&1 || ! id nobody >/dev/null 2>&1; then
  echo "SKIP: needs root, setfacl/getfacl, runuser and the 'nobody' account (apt install acl)"; echo "Passed: 0   Failed: 0   Skipped: 1"; exit 0
fi
SCRATCH="$(mktemp -d)"; trap 'rm -rf "$SCRATCH"' EXIT
chmod 0755 "$SCRATCH"
# Real ACL support on this filesystem? Otherwise every assertion below would be vacuous.
probe="$SCRATCH/probe"; mkdir "$probe"
if ! setfacl -m u:nobody:rwx "$probe" 2>/dev/null || ! getfacl -p "$probe" | grep -q '^user:nobody:rwx'; then
  echo "SKIP: this filesystem does not support POSIX ACLs"; echo "Passed: 0   Failed: 0   Skipped: 1"; exit 0
fi
rmdir "$probe"

export SUPREME_APP_DIR="$SCRATCH/app" SUPREME_CONFIG_DIR="$SCRATCH/etc" SUPREME_DATA_DIR="$SCRATCH/data" SUPREME_BACKUP_DIR="$SCRATCH/bak"
export SUPREME_USER="nobody" SUPREME_GROUP="nogroup"
export SUPREME_SECRETS_DIR="$SCRATCH/etc/secrets"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
# shellcheck source=../lib/deploy-steps.sh
source "${SCRIPT_DIR}/lib/deploy-steps.sh"
set -uo pipefail

D="$SUPREME_SECRETS_DIR"
fresh() { rm -rf "$SCRATCH/etc"; mkdir -p "$SCRATCH/etc"; chmod 0755 "$SCRATCH/etc"; mkdir "$D"; }
eff() { getfacl -p "$D" 2>/dev/null | awk -F'[:\t#]+' '$1=="user" && $2=="nobody" {for(i=1;i<=NF;i++) if($i=="effective") {print $(i+1); exit} print $3; exit}'; }
can_write() { runuser -u nobody -- test -w "$D" && echo yes || echo no; }
audit() { RUNTIME_CHECK_FAILED=0; RUNTIME_CHECK_WARNING=0; AUDIT_OUT="$(audit_secrets_dir_policy "$D" "${1:-yes}" 2>&1)"; AUDIT_FAILED=$(echo "$AUDIT_OUT" | grep -c '^  FAIL'); }
hub_state() { fresh; chown "root:nogroup" "$D"; setfacl -m u:nobody:rwx "$D"; chmod 0750 "$D"; }   # exactly what the live Hub shows

echo "=== the live Hub's state, reproduced ==="
hub_state
eq "reproduced: named entry says rwx but the EFFECTIVE permission is r-x" "$(getfacl -p "$D" | grep '^user:nobody' | grep -o 'effective:[rwx-]*')" "effective:r-x"
eq "reproduced: mask is r-x"                                            "$(getfacl -p "$D" | grep '^mask::')" "mask::r-x"
eq "the kernel agrees: the gateway account cannot write there"          "$(can_write)" "no"
echo "--- the old audit logic (grep for the entry line) passes this broken state — proof it was blind:"
getfacl -p "$D" | grep -q "^user:nobody:rwx" && pass "old check 'grep ^user:nobody:rwx' would have PASSED (this is the bug)" || fail "old check would pass" "line missing"
if ! declare -F audit_secrets_dir_policy >/dev/null; then fail "audit_secrets_dir_policy exists in lib/common.sh" "not defined"; else
  audit yes
  [ "$AUDIT_FAILED" -ge 1 ] && pass "the corrected audit REJECTS the Hub's state" || fail "the corrected audit rejects the Hub's state" "no FAIL line"
  echo "$AUDIT_OUT" | grep -q 'effective' && pass "...and says the EFFECTIVE permission is the problem" || fail "audit names the effective permission" "$(echo "$AUDIT_OUT" | head -3)"
  echo "$AUDIT_OUT" | grep -q 'r-x' && pass "...citing the actual effective value (r-x)" || fail "audit cites r-x" "$(echo "$AUDIT_OUT" | head -3)"
fi

echo "=== apply_secrets_dir_policy repairs it, loudly, in one step ==="
if ! declare -F apply_secrets_dir_policy >/dev/null; then fail "apply_secrets_dir_policy exists in lib/common.sh" "not defined"; else
  OUT="$(apply_secrets_dir_policy "$D" 2>&1)"; rc=$?
  eq "returns success" "$rc" "0"
  eq "gateway account effective permission is now rwx" "$(eff)" "rwx"
  eq "the kernel agrees: the gateway account CAN write" "$(can_write)" "yes"
  eq "owner:group is root:nogroup" "$(stat -c '%U:%G' "$D")" "root:nogroup"
  echo "$OUT" | grep -qi 'repair' && pass "the repair is LOGGED, not silent" || fail "repair is logged" "$OUT"
  echo "$OUT" | grep -q 'r-x' && pass "...and names what it found (effective r-x)" || fail "repair names the old effective value" "$OUT"
  audit yes; eq "the audit now accepts the state" "$AUDIT_FAILED" "0"
  before="$(getfacl -p "$D")"; OUT2="$(apply_secrets_dir_policy "$D" 2>&1)"; after="$(getfacl -p "$D")"
  eq "idempotent: a second apply changes nothing" "$after" "$before"
  echo "$OUT2" | grep -qi 'repair' && fail "idempotent apply is quiet" "$OUT2" || pass "idempotent apply logs no repair"
  eq "other has no access" "$(getfacl -p "$D" | grep '^other::')" "other::---"
  eq "the owning group entry is r-x (group members other than the gateway user cannot write)" "$(getfacl -p "$D" | grep '^group::')" "group::r-x"
fi

echo "=== every script path that used to reset the mask now preserves it ==="
fresh; apply_secrets_dir_policy "$D" >/dev/null 2>&1
echo t > "$D/token-secret"; echo p > "$D/postgres-password"
ensure_driver_secret_encryption_key >/dev/null 2>&1
eq "ensure_driver_secret_encryption_key keeps effective rwx" "$(eff)" "rwx"
eq "...and mints the key" "$([ -s "$D/driver_secret_encryption_key" ] && echo yes || echo no)" "yes"
harden_secrets_dir "$D" >/dev/null 2>&1
eq "harden_secrets_dir keeps effective rwx" "$(eff)" "rwx"
hub_state; echo t > "$D/token-secret"; echo p > "$D/postgres-password"
load_secrets >/dev/null 2>&1   # the update.sh path
eq "load_secrets (the update path) REPAIRS the Hub's state instead of deepening it" "$(eff)" "rwx"
eq "...and the gateway account can write afterwards" "$(can_write)" "yes"
fresh; chown root:nogroup "$D"; setfacl -m u:nobody:rwx "$D"; chmod 0750 "$D"   # install.sh: create_directories then persist_secrets
apply_secrets_dir_policy "$D" >/dev/null 2>&1; ensure_driver_secret_encryption_key >/dev/null 2>&1; harden_secrets_dir "$D" >/dev/null 2>&1
eq "install order (create_directories -> persist_secrets) ends with effective rwx" "$(eff)" "rwx"

echo "=== no write window while the policy is (re)applied ==="
fresh; apply_secrets_dir_policy "$D" >/dev/null 2>&1
LOG="$SCRATCH/writer.log"; : > "$LOG"
( cd /; runuser -u nobody -- bash -c 'end=$((SECONDS+4)); i=0; while [ $SECONDS -lt $end ]; do i=$((i+1)); if : > "$0/w.$i" 2>/dev/null; then rm -f "$0/w.$i"; else echo DENIED >> "$1"; fi; done; echo "attempts=$i" >> "$1"' "$D" "$LOG" ) &
wpid=$!; sleep 0.3
for _ in $(seq 1 150); do apply_secrets_dir_policy "$D" >/dev/null 2>&1; done
wait $wpid
eq "the gateway account was NEVER denied while the policy was re-applied 150 times" "$(grep -c DENIED "$LOG")" "0"
echo "   ($(grep attempts "$LOG"))"

echo "=== unexpected ACL entries, default ACLs and loose bits are detected and removed ==="
for entry in "u:bin:rwx" "g:daemon:r-x" "o::r-x"; do
  fresh; apply_secrets_dir_policy "$D" >/dev/null 2>&1; setfacl -m "$entry" "$D"
  audit yes; [ "$AUDIT_FAILED" -ge 1 ] && pass "audit rejects an extra entry '$entry'" || fail "audit rejects '$entry'" "$(echo "$AUDIT_OUT" | tail -3)"
  apply_secrets_dir_policy "$D" >/dev/null 2>&1; audit yes; eq "apply removes '$entry'" "$AUDIT_FAILED" "0"
done
fresh; apply_secrets_dir_policy "$D" >/dev/null 2>&1; setfacl -d -m u:bin:rwx "$D"
audit yes; [ "$AUDIT_FAILED" -ge 1 ] && pass "audit rejects a DEFAULT ACL on the directory (it would be inherited by every new secret)" || fail "audit rejects a default ACL" "$(echo "$AUDIT_OUT" | tail -3)"
apply_secrets_dir_policy "$D" >/dev/null 2>&1
eq "apply removes the default ACL" "$(getfacl -p "$D" | grep -c '^default:')" "0"
for m in 0700 0750; do
  fresh; apply_secrets_dir_policy "$D" >/dev/null 2>&1; chmod "$m" "$D"
  audit yes; [ "$AUDIT_FAILED" -ge 1 ] && pass "audit rejects a bare chmod $m (mask reset)" || fail "audit rejects chmod $m" "$(echo "$AUDIT_OUT" | tail -3)"
done

echo "=== inherited ACLs cannot undermine the secret files ==="
fresh; apply_secrets_dir_policy "$D" >/dev/null 2>&1; setfacl -d -m u:bin:rwx "$D"        # a default ACL a careless admin added
echo key > "$D/hub_identity"; echo k > "$D/token-secret"
eq "precondition: the new file INHERITED a named ACL entry" "$(getfacl -p "$D/hub_identity" | grep -c '^user:bin:')" "1"
audit yes; echo "$AUDIT_OUT" | grep -qi 'hub_identity.*ACL\|ACL.*hub_identity' && pass "audit flags the file with an extended ACL" || fail "audit flags the extended file ACL" "$(echo "$AUDIT_OUT" | tail -4)"
apply_secrets_dir_policy "$D" >/dev/null 2>&1; harden_secrets_dir "$D" >/dev/null 2>&1
eq "after hardening the file has NO extended ACL entries" "$(getfacl -p "$D/hub_identity" | grep -cE '^(user|group):[^:]+:|^default:')" "0"
eq "hub_identity is 0600 owned by the gateway account" "$(stat -c '%a %U' "$D/hub_identity")" "600 nobody"
eq "token-secret is 0640 owned by root" "$(stat -c '%a %U' "$D/token-secret")" "640 root"
eq "the 'bin' account cannot read the identity" "$(runuser -u bin -- test -r "$D/hub_identity" 2>/dev/null && echo yes || echo no)" "no"

echo "=== gateway-write=no (the isolated layout's shared dir): the gateway must NOT write ==="
fresh; apply_secrets_dir_policy "$D" no >/dev/null 2>&1
eq "the gateway account cannot write" "$(can_write)" "no"
eq "no named-user entry exists" "$(getfacl -p "$D" | grep -c '^user:nobody')" "0"
audit no; eq "audit(no) accepts it" "$AUDIT_FAILED" "0"
audit yes; [ "$AUDIT_FAILED" -ge 1 ] && pass "audit(yes) rejects it (a gateway that must write cannot)" || fail "audit(yes) rejects a read-only dir" "-"
fresh; apply_secrets_dir_policy "$D" yes >/dev/null 2>&1; audit no
[ "$AUDIT_FAILED" -ge 1 ] && pass "audit(no) rejects a gateway-writable dir (isolation breach)" || fail "audit(no) rejects a writable dir" "-"

echo "=== fault injection: each layer must work on its own (the layers are redundant by design) ==="
SHIM="$SCRATCH/shim"; mkdir -p "$SHIM"
REAL_SETFACL="$(command -v setfacl)"; REAL_GETFACL="$(command -v getfacl)"
# (a) apply "succeeds" but a sabotaged setfacl leaves the mask at r-x: the post-condition check must refuse to call that success.
printf '#!/bin/bash\n"%s" "$@" || exit $?\ncase "$*" in *--set*) "%s" -m m::r-x "${@: -1}" ;; esac\n' "$REAL_SETFACL" "$REAL_SETFACL" > "$SHIM/setfacl"; chmod +x "$SHIM/setfacl"
fresh; OUT="$(PATH="$SHIM:$PATH" apply_secrets_dir_policy "$D" 2>&1)"; rc=$?
eq "apply returns FAILURE when the effective permission is not rwx afterwards" "$rc" "1"
echo "$OUT" | grep -q "not rwx" && pass "...and says why" || fail "apply explains the failure" "$OUT"
# (b) the ACL looks perfect but the kernel denies the account (it cannot even traverse to the directory): only the kernel probe sees it.
fresh; apply_secrets_dir_policy "$D" >/dev/null 2>&1; chmod 0700 "$SCRATCH/etc"
audit yes; chmod 0755 "$SCRATCH/etc"
echo "$AUDIT_OUT" | grep -q 'kernel DENIES' && pass "the kernel probe alone catches a directory the account cannot actually write" || fail "kernel probe catches an unreachable directory" "$(echo "$AUDIT_OUT" | tail -4)"
echo "$AUDIT_OUT" | grep -qE "unexpected ACL entry|effective permission for nobody is '" && fail "(b) isolates the kernel probe" "ACL layers also fired" || pass "...while the ACL layers stayed quiet (the layers are independent)"
# (c) every ACL entry is on the allow-list but the tool reports a reduced effective permission: only the effective check sees it.
printf '#!/bin/bash\n"%s" "$@" | sed -E "s/^(user:nobody:rwx)$/\\1\t#effective:r-x/"\n' "$REAL_GETFACL" > "$SHIM/getfacl"; chmod +x "$SHIM/getfacl"
fresh; apply_secrets_dir_policy "$D" >/dev/null 2>&1
RUNTIME_CHECK_FAILED=0; AUDIT_OUT="$(PATH="$SHIM:$PATH" audit_secrets_dir_policy "$D" yes 2>&1)"
echo "$AUDIT_OUT" | grep -q "effective permission for nobody is 'r-x'" && pass "the effective-permission check alone catches a reduced #effective" || fail "effective check catches #effective:r-x" "$(echo "$AUDIT_OUT" | tail -4)"
eq "secrets_dir_effective_perm reads #effective (unit)" "$(PATH="$SHIM:$PATH" secrets_dir_effective_perm "$D" nobody)" "r-x"
hub_state; eq "secrets_dir_effective_perm on the Hub's state (unit)" "$(secrets_dir_effective_perm "$D" nobody)" "r-x"

echo "=== the REAL security-audit.sh, end to end, against the reproduced Hub state ==="
run_audit() { ( cd "$SCRATCH" && SUPREME_USER=nobody SUPREME_GROUP=nogroup SUPREME_SECRETS_DIR="$D" SUPREME_CONFIG_DIR="$SCRATCH/etc" SUPREME_APP_DIR="$SCRATCH/app" SUPREME_DATA_DIR="$SCRATCH/data" timeout 120 bash "$SCRIPT_DIR/security-audit.sh" 2>&1 ); }
hub_state; echo k > "$D/token-secret"; chmod 640 "$D/token-secret"; chown root:nogroup "$D/token-secret"
A="$(run_audit)"; echo "$A" | grep -q '^Result: ISSUES FOUND' && pass "security-audit.sh exits with ISSUES FOUND on the Hub's ACL state" || fail "security-audit.sh reports issues on the Hub state" "$(echo "$A" | tail -3)"
echo "$A" | grep -E '^  FAIL' | grep -q "effective permission for nobody is 'r-x'" && pass "...with the effective-permission failure named" || fail "audit names the effective permission" "$(echo "$A" | grep '^  FAIL' | head -3)"
apply_secrets_dir_policy "$D" >/dev/null 2>&1
A2="$(run_audit)"
[ "$(echo "$A2" | grep -E '^  FAIL' | grep -c "$D")" = "0" ] && pass "after the policy is applied no secrets-directory check fails" || fail "no secrets-dir failures after apply" "$(echo "$A2" | grep -E '^  FAIL' | grep "$D" | head -3)"
echo "$A2" | grep -q "effective permission for nobody is rwx" && pass "...and the audit affirmatively reports effective rwx" || fail "audit reports effective rwx" "-"

echo "=== the scripts use the single function (no bare chmod on the secrets dir) ==="
for s in install.sh restore.sh recover.sh lib/common.sh; do
  hits=$(grep -nE 'chmod 0750 "(\$SUPREME_SECRETS_DIR|\$\{config_building\}/secrets)"|chmod 0750 "\$dir"' "$SCRIPT_DIR/$s" | grep -v '^[0-9]*:\s*#' | head -2)
  [ -z "$hits" ] && pass "$s has no bare 'chmod 0750' on the secrets directory" || fail "$s has no bare chmod on the secrets dir" "$hits"
done
for s in install.sh restore.sh recover.sh; do grep -qE "apply_secrets_dir_policy|harden_secrets_dir" "$SCRIPT_DIR/$s" && pass "$s applies the policy (directly or via harden_secrets_dir)" || fail "$s applies the policy" "not referenced"; done
grep -q "apply_secrets_dir_policy" "$SCRIPT_DIR/lib/common.sh" && grep -n 'ensure_driver_secret_encryption_key() {' -A6 "$SCRIPT_DIR/lib/common.sh" | grep -q apply_secrets_dir_policy && pass "ensure_driver_secret_encryption_key (the update path) applies the policy" || fail "ensure_driver_secret_encryption_key applies the policy" "not found"
grep -q "audit_secrets_dir_policy" "$SCRIPT_DIR/security-audit.sh" && pass "security-audit.sh uses the effective-permission audit" || fail "security-audit.sh uses audit_secrets_dir_policy" "not referenced"
grep -nE 'grep -q "\^user:\$\{SUPREME_USER\}:rwx"' "$SCRIPT_DIR/security-audit.sh" >/dev/null && fail "the entry-line-only ACL check is gone from security-audit.sh" "still present" || pass "the entry-line-only ACL check is gone from security-audit.sh"

echo ""; echo "Passed: ${PASS}   Failed: ${FAIL}   Skipped: ${SKIP}"; [ "$FAIL" -eq 0 ]

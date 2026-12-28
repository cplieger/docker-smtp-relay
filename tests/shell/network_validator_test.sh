#!/usr/bin/env bash
# validate_accepted_networks(): ACCEPTED_NETWORKS becomes Postfix's mynetworks, so an
# entry that is too wide, or that main.cf would expand, makes an open relay. What
# else can be wrong with a network, Postfix says (tests/image-test.sh).
#   SC2015: lib.sh's ok/no return 0, so `[ c ] && ok || no` cannot misfire.
# shellcheck disable=SC2015
set -u

# shellcheck source-path=SCRIPTDIR
. "$(dirname -- "$0")/lib.sh"
new_workdir >/dev/null

# The path stays overridable, so a red-check can point it at a changed copy.
ENTRYPOINT="${VALIDATE_SH:-$REPO_ROOT/validate.sh}"
load_function sanitize_token
load_function warn_public_network
load_function validate_accepted_networks

# net LIST WANT -- WANT is "ok", or a part of the message of the refusal or warning.
net() {
  rc=0
  log=$(validate_accepted_networks "$1" 2>&1) || rc=$?
  case "$2" in
    ok) [ "$rc" -eq 0 ] && [ -z "$log" ] ;;
    *private*) [ "$rc" -eq 0 ] && [[ $log == *"$2"* ]] ;;
    *) [ "$rc" -ne 0 ] && [[ $log == *"$2"* ]] ;;
  esac && ok "$1: $2" || no "$1: $2" "rc=$rc, log: $log"
}

wide='needs a prefix from /8'
for entry in 0.0.0.0/0 ::/0 10.0.0.0/7 0.0.0.0/00 0.0.0.0/08 10.0.0.0/ fd00::/200 0.0.0.0/4294967296 0.0.0.0/18446744073709551616; do
  net "$entry" "$wide"
done
no_address='no IP address and no network'
# shellcheck disable=SC2016 # Postfix would expand this one
for entry in static:all '$mynetworks_style' /etc/hosts '!10.0.0.0/8' '10.0.0.0/x' '#10.0.0.0/8' '{10.0.0.0/8}' '10.0.0.0/8,0.0.0.0'; do
  net "$entry" "$no_address"
done
net '192.168.0.0/16 0.0.0.0/0' "$wide"

# A prefix of 8 or more can still name strangers, for example a mistyped one.
public='not inside private address space'
for entry in 192.168.0.0/8 2000::/16 fc5::/16 ::1/8 8.8.8.8 172.15.0.0/16; do
  net "$entry" "$public"
done
net '192.168.0.0/16 172.16.0.0/12 10.0.0.0/8 fd00::/8 [fd00::]/8 [fd00::5] 192.168.5.5 100.64.0.0/10 ::1/128 127.0.0.1/32' ok

report

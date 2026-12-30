#!/usr/bin/env bash
# check_accepted_networks() and check_recipient_filter() read what postmap prints.
# Postfix also warns about the machine, for example one without IPv6, and that is no
# fault of a setting. tests/image-test.sh asks the real postmap about wrong settings.
#   SC2015: lib.sh's ok/no return 0, so `[ c ] && ok || no` cannot misfire.
#   SC2034: the extracted functions read these variables.
# shellcheck disable=SC2015,SC2034
set -u

# shellcheck source-path=SCRIPTDIR
. "$(dirname -- "$0")/lib.sh"
new_workdir >/dev/null

EP_SH=$ENTRYPOINT
load_function check_accepted_networks
load_function timeout_log_fields
ENTRYPOINT="$REPO_ROOT/recipient-filter.sh"
load_function check_recipient_filter
load_function refuse_empty_recipient_filter
ENTRYPOINT="$REPO_ROOT/validate.sh"
load_function sanitize_token
ENTRYPOINT=$EP_SH

STARTUP_CMD_TIMEOUT=30
CONF_DIR=/etc/postfix
MYNETWORKS_VALUE='127.0.0.0/8 10.0.0.0/8'
RECIPIENT_RESTRICTIONS='a@b.example /x/'
no_ipv6='postmap: warning: inet_protocols: disabling IPv6 name/address support: Address family not supported by protocol'
tab=$(printf '\t')
refused="q7probe@nonce-a.invalid${tab}REJECT
k2xrf@check-b.test${tab}REJECT
v4yqz@trial-c.example${tab}REJECT"

# Stands in for `timeout -k 5 N postmap ...`.
timeout() {
  cat >/dev/null
  printf '%s\n' "$SAID"
  return "$STATUS"
}

# answer FUNCTION STATUS SAID WANT_RC WANT_LOG NAME
answer() {
  STATUS=$2 SAID=$3
  rc=0
  log=$(
    RECIPIENT_RULES=2
    "$1" 2>&1 </dev/null
  ) || rc=$?
  [ "$rc" -eq "$4" ] && [[ $log == *"$5"* ]] && ok "$6" || no "$6" "rc=$rc, log: $log"
}

n=check_accepted_networks
answer $n 0 OK 0 '' 'good networks'
answer $n 0 "$no_ipv6
OK" 0 '' 'good networks on a machine without IPv6'
answer $n 0 "$no_ipv6
postmap: warning: cidr map {{127.0.0.0/8 OK}, {10.1.2.3/8 OK}}, line 2: non-null host address bits in \"10.1.2.3/8\", perhaps you should use \"10.0.0.0/8\" instead: skipping this rule
OK" 2 'network in ACCEPTED_NETWORKS" postfix="non-null host address bits in 10.1.2.3/8, perhaps you should use 10.0.0.0/8 instead"' 'a network Postfix leaves out'
answer $n 1 'postmap: fatal: config variable myhostname: bad domain' 1 'postfix="postmap: fatal: config variable myhostname: bad domain"' 'a fault that is none of the networks'
answer $n 143 '' 1 'reason=timeout' 'postmap hangs'

f=check_recipient_filter
answer $f 0 "$refused" 0 'configured" rules=2' 'a good filter'
answer $f 0 "$no_ipv6
$refused" 0 'configured" rules=2' 'a good filter on a machine without IPv6'
answer $f 0 "postmap: warning: regexp map /etc/postfix/recipient_access, line 2: Missing ')'
$refused" 0 'configured" rules=1' 'one pattern left out'
answer $f 0 "postmap: warning: regexp map /etc/postfix/recipient_access, line 1: Missing ')'
postmap: warning: regexp map /etc/postfix/recipient_access, line 2: Missing ')'
$refused" 2 'no entry of RECIPIENT_RESTRICTIONS can be used' 'every pattern left out'
answer $f 0 "q7probe@nonce-a.invalid${tab}REJECT
k2xrf@check-b.test${tab}OK
v4yqz@trial-c.example${tab}REJECT" 0 'configured" rules=2' 'a pattern for every domain below .test'
answer $f 0 "q7probe@nonce-a.invalid${tab}REJECT
k2xrf@check-b.test${tab}OK
v4yqz@trial-c.example${tab}OK" 2 'probably lets everybody through' 'two made-up addresses pass'
answer $f 1 'postmap: fatal: open /etc/postfix/main.cf: Permission denied' 1 'could not read the recipient filter' 'postmap fails'

report

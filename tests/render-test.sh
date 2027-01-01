#!/bin/sh
# Golden-file tests for the entrypoint's config generation. Regenerate the
# fixtures after an intended change with: sh tests/render-test.sh --record
set -eu

CDPATH=''
SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
ENTRYPOINT_DIR="${ENTRYPOINT_DIR:-$(dirname -- "$SCRIPT_DIR")}"
ENTRYPOINT="$ENTRYPOINT_DIR/entrypoint.sh"
GOLDEN_DIR="$SCRIPT_DIR/golden"
MASTER_SEED="$GOLDEN_DIR/master.cf.seed"

RECORD=0
[ "${1:-}" = "--record" ] && RECORD=1
[ "$RECORD" = "1" ] && mkdir -p "$GOLDEN_DIR"

pass=0
fail=0

# check_ok NAME VAR=VAL... — render must exit 0; generated files are normalized
# (the temp CONF_DIR path -> @CONF_DIR@) before the golden comparison. master.cf
# starts as MASTER_SEED: a case with no NAME.master.cf golden must leave it
# byte-identical, which is what a render without METRICS_PORT promises.
check_ok() {
  _name=$1
  shift
  _tmp=$(mktemp -d)
  cp "$MASTER_SEED" "$_tmp/master.cf"

  if env -i PATH="$PATH" CONF_DIR="$_tmp" "$@" sh "$ENTRYPOINT" render >/dev/null 2>&1; then
    :
  else
    _rc=$?
    printf 'FAIL %s: render exited %d, expected 0\n' "$_name" "$_rc" >&2
    fail=$((fail + 1))
    rm -rf "$_tmp"
    return
  fi

  _ok=1
  sed "s#${_tmp}#@CONF_DIR@#g" "$_tmp/main.cf" >"$_tmp/main.norm"
  if [ "$RECORD" = "1" ]; then
    cp "$_tmp/main.norm" "$GOLDEN_DIR/$_name.main.cf"
  elif ! diff -u "$GOLDEN_DIR/$_name.main.cf" "$_tmp/main.norm" >&2; then
    printf 'FAIL %s: main.cf differs from golden\n' "$_name" >&2
    _ok=0
  fi

  if [ -f "$_tmp/recipient_access" ]; then
    if [ "$RECORD" = "1" ]; then
      cp "$_tmp/recipient_access" "$GOLDEN_DIR/$_name.recipient_access"
    elif ! diff -u "$GOLDEN_DIR/$_name.recipient_access" "$_tmp/recipient_access" >&2; then
      printf 'FAIL %s: recipient_access differs from golden\n' "$_name" >&2
      _ok=0
    fi
  elif [ "$RECORD" = "1" ]; then
    # Keep regeneration symmetric: a golden case that no longer produces the
    # optional recipient_access artifact must have its obsolete fixture
    # removed, or the very next normal run fails on the stale file.
    rm -f "$GOLDEN_DIR/$_name.recipient_access"
  elif [ -f "$GOLDEN_DIR/$_name.recipient_access" ]; then
    printf 'FAIL %s: golden recipient_access exists but render produced none\n' "$_name" >&2
    _ok=0
  fi

  if cmp -s "$MASTER_SEED" "$_tmp/master.cf"; then
    if [ "$RECORD" = "1" ]; then
      rm -f "$GOLDEN_DIR/$_name.master.cf"
    elif [ -f "$GOLDEN_DIR/$_name.master.cf" ]; then
      printf 'FAIL %s: golden master.cf exists but render left the seed unchanged\n' "$_name" >&2
      _ok=0
    fi
  elif [ "$RECORD" = "1" ]; then
    cp "$_tmp/master.cf" "$GOLDEN_DIR/$_name.master.cf"
  elif ! diff -u "$GOLDEN_DIR/$_name.master.cf" "$_tmp/master.cf" >&2; then
    printf 'FAIL %s: master.cf differs from golden (or from the seed, if no golden exists)\n' "$_name" >&2
    _ok=0
  fi

  if [ "$_ok" = "1" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
  fi
  rm -rf "$_tmp"
}

# check_master_cf NAME SEED EXPECTED VAR=VAL...: render over a master.cf copied
# from SEED must exit 0 and leave exactly EXPECTED. SEED is a previous render's
# output where a restart re-renders over the file it left behind.
check_master_cf() {
  _name=$1
  _seed=$2
  _want=$3
  shift 3
  _tmp=$(mktemp -d)
  if ! cp "$_seed" "$_tmp/master.cf"; then
    printf 'FAIL %s: no seed at %s\n' "$_name" "$_seed" >&2
    fail=$((fail + 1))
    rm -rf "$_tmp"
    return
  fi
  if env -i PATH="$PATH" CONF_DIR="$_tmp" "$@" sh "$ENTRYPOINT" render >/dev/null 2>&1; then
    if diff -u "$_want" "$_tmp/master.cf" >&2; then
      pass=$((pass + 1))
    else
      printf 'FAIL %s: master.cf differs from %s\n' "$_name" "$_want" >&2
      fail=$((fail + 1))
    fi
  else
    _rc=$?
    printf 'FAIL %s: render exited %d, expected 0\n' "$_name" "$_rc" >&2
    fail=$((fail + 1))
  fi
  rm -rf "$_tmp"
}

# check_fail NAME EXPECTED_CODE VAR=VAL... — render must exit EXPECTED_CODE
# (config failures are 2).
check_fail() {
  _name=$1
  _want=$2
  shift 2
  _tmp=$(mktemp -d)

  if env -i PATH="$PATH" CONF_DIR="$_tmp" "$@" sh "$ENTRYPOINT" render >/dev/null 2>&1; then
    _rc=0
  else
    _rc=$?
  fi

  if [ "$_rc" = "$_want" ]; then
    pass=$((pass + 1))
  else
    printf 'FAIL %s: render exited %d, expected %d\n' "$_name" "$_rc" "$_want" >&2
    fail=$((fail + 1))
  fi
  rm -rf "$_tmp"
}

# check_log NAME EXPECTED_CODE LOG_SNIPPET VAR=VAL... — check_ok/check_fail discard
# stderr, so structured log contracts are pinned through this helper instead.
check_log() {
  _name=$1
  _want=$2
  _snippet=$3
  shift 3
  _tmp=$(mktemp -d)
  _stderr_file=$(mktemp)
  if env -i PATH="$PATH" CONF_DIR="$_tmp" "$@" sh "$ENTRYPOINT" render >/dev/null 2>"$_stderr_file"; then
    _rc=0
  else
    _rc=$?
  fi
  _stderr=$(cat "$_stderr_file")
  rm -f "$_stderr_file"
  rm -rf "$_tmp"
  if [ "$_rc" != "$_want" ]; then
    printf 'FAIL %s: render exited %d, expected %d (stderr: %s)\n' "$_name" "$_rc" "$_want" "$_stderr" >&2
    fail=$((fail + 1))
    return
  fi
  case "$_stderr" in
    *"$_snippet"*) pass=$((pass + 1)) ;;
    *)
      printf 'FAIL %s: stderr missing "%s" (stderr: %s)\n' "$_name" "$_snippet" "$_stderr" >&2
      fail=$((fail + 1))
      ;;
  esac
}

# --- Valid configurations -------------------------------------------------
check_ok minimal \
  RELAY_HOST=email-smtp.us-east-1.amazonaws.com

check_ok sasl \
  RELAY_HOST=email-smtp.us-east-1.amazonaws.com \
  RELAY_LOGIN=AKIAEXAMPLE \
  RELAY_PASSWORD=secret-token

# The same config when the password stands in a file, which render does not need.
check_ok sasl \
  RELAY_HOST=email-smtp.us-east-1.amazonaws.com \
  RELAY_LOGIN=AKIAEXAMPLE \
  RELAY_PASSWORD_FILE=/run/secrets/absent

check_ok recipients \
  RELAY_HOST=smtp.example.com \
  "RECIPIENT_RESTRICTIONS=alerts@example.com example.org /^ops@example\.net$/"

# An entry that is no address, no domain and no pattern is left out with a warning,
# and its line stays, because Postfix names a pattern by its line.
check_ok recipients-mixed-never-match \
  RELAY_HOST=smtp.example.com \
  "RECIPIENT_RESTRICTIONS=user@example.com .example.com foo/bar user@.example.com @example.com user@ // //!/x/ /x/!// example.org"

check_ok ipv6-relay \
  RELAY_HOST=2001:db8::1

# The same address in the brackets Postfix writes it in.
check_ok ipv6-relay \
  "RELAY_HOST=[2001:db8::1]"

check_ok ipv6-networks \
  RELAY_HOST=smtp.example.com \
  "ACCEPTED_NETWORKS=192.168.0.0/16 fd00::/8 192.168.5.5 fd12::5 [fd12:1::]/64"

check_ok custom-port-tls \
  RELAY_HOST=smtp.example.com \
  RELAY_PORT=465 \
  SMTP_TLS_SECURITY_LEVEL=encrypt \
  MESSAGE_SIZE_LIMIT=41943040 \
  ACCEPTED_NETWORKS=10.10.0.0/16 \
  SMTP_HOSTNAME=relay.example.com

# dane obtains TLS policy from DNSSEC-validated TLSA records; the render must
# add smtp_dns_support_level = dnssec (postconf(5): DANE is disabled at the
# default dns support level) while keeping STARTTLS wrappermode off.
check_ok dane-relay \
  RELAY_HOST=smtp.example.com \
  SMTP_TLS_SECURITY_LEVEL=dane

# dane-only is a mandatory level, so it satisfies implicit TLS on 465:
# dnssec support line plus wrappermode = yes.
check_ok dane-only-465 \
  RELAY_HOST=smtp.example.com \
  RELAY_PORT=465 \
  SMTP_TLS_SECURITY_LEVEL=dane-only

# fingerprint renders the operator's trust anchors (space-separated tokens of
# colon-separated hex pairs) and the digest — explicit even at the sha256
# default, for auditability. No dnssec line.
check_ok fingerprint-relay \
  RELAY_HOST=smtp.example.com \
  SMTP_TLS_SECURITY_LEVEL=fingerprint \
  "SMTP_TLS_FINGERPRINT_CERT_MATCH=00:11:22:33:44:55:66:77:88:99:aa:bb:cc:dd:ee:ff:00:11:22:33:44:55:66:77:88:99:aa:bb:cc:dd:ee:ff AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99"

# Inbound STARTTLS is opt-in: a mounted cert/key pair renders the smtpd_tls_*
# block with the level defaulting to may (opportunistic). The paths are
# illustrative — render mode deliberately does not require the files to
# exist (that filesystem contract is run-mode-only).
check_ok smtpd-tls \
  RELAY_HOST=smtp.example.com \
  SMTPD_TLS_CERT_FILE=/certs/smtpd.pem \
  SMTPD_TLS_KEY_FILE=/certs/smtpd.key

# encrypt requires TLS from every inbound sender.
check_ok smtpd-tls-encrypt \
  RELAY_HOST=smtp.example.com \
  SMTPD_TLS_CERT_FILE=/certs/smtpd.pem \
  SMTPD_TLS_KEY_FILE=/certs/smtpd.key \
  SMTPD_TLS_SECURITY_LEVEL=encrypt

# The SASL map type is load-bearing, and its golden diff reads as cosmetic:
# Alpine builds Postfix without Berkeley DB, so a hash:/btree: prefix opens FATALLY
# at the first lookup and every message defers with dsn=4.3.0 while the TCP-220
# healthcheck stays green. Assert the rendered prefix directly, so a regression
# names the cause instead of showing a one-word fixture diff.
check_sasl_map_type() {
  _tmp=$(mktemp -d)
  if env -i PATH="$PATH" CONF_DIR="$_tmp" \
    RELAY_HOST=smtp.example.com RELAY_LOGIN=user "RELAY_PASSWORD=aaaa bbbb cccc dddd" \
    sh "$ENTRYPOINT" render >/dev/null 2>&1; then
    # Guard the capture: under `set -eu` a grep that matches nothing would exit
    # the whole suite here, losing both the tally and the reason.
    if _line=$(grep '^smtp_sasl_password_maps' "$_tmp/main.cf"); then
      case "$_line" in
        "smtp_sasl_password_maps = lmdb:$_tmp/sasl_passwd")
          pass=$((pass + 1))
          ;;
        *)
          printf 'FAIL sasl-map-type: rendered "%s", expected an lmdb: map (hash:/btree: cannot be opened in this build)\n' \
            "$_line" >&2
          fail=$((fail + 1))
          ;;
      esac
    else
      printf 'FAIL sasl-map-type: render produced no smtp_sasl_password_maps line at all\n' >&2
      fail=$((fail + 1))
    fi
  else
    _rc=$?
    printf 'FAIL sasl-map-type: render exited %d, expected 0\n' "$_rc" >&2
    fail=$((fail + 1))
  fi
  rm -rf "$_tmp"
}

check_sasl_map_type

# METRICS_PORT adds one spawn(8) service to master.cf and nothing to main.cf.
check_ok metrics \
  RELAY_HOST=email-smtp.us-east-1.amazonaws.com \
  METRICS_PORT=9154

# Independent of the goldens, so re-recording a main.cf that METRICS_PORT
# changed still fails.
if cmp -s "$GOLDEN_DIR/minimal.main.cf" "$GOLDEN_DIR/metrics.main.cf"; then
  pass=$((pass + 1))
else
  printf 'FAIL metrics-main-cf: METRICS_PORT changed main.cf (metrics.main.cf differs from minimal.main.cf)\n' >&2
  fail=$((fail + 1))
fi
if [ "$(grep -c '^9154 *inet .* spawn$' "$GOLDEN_DIR/metrics.master.cf" || true)" = 1 ]; then
  pass=$((pass + 1))
else
  printf 'FAIL metrics-service: metrics.master.cf does not hold exactly one inet spawn service on 9154\n' >&2
  fail=$((fail + 1))
fi

# A restart renders over the file the last start left: one service, not two.
check_master_cf metrics-rerender "$GOLDEN_DIR/metrics.master.cf" "$GOLDEN_DIR/metrics.master.cf" \
  RELAY_HOST=email-smtp.us-east-1.amazonaws.com \
  METRICS_PORT=9154

# A CONF_DIR that outlives a METRICS_PORT removal gets the stock file back.
check_master_cf metrics-removed "$GOLDEN_DIR/metrics.master.cf" "$MASTER_SEED" \
  RELAY_HOST=email-smtp.us-east-1.amazonaws.com

check_master_cf metrics-empty "$MASTER_SEED" "$MASTER_SEED" \
  RELAY_HOST=email-smtp.us-east-1.amazonaws.com \
  METRICS_PORT=

check_master_cf metrics-leading-zero "$MASTER_SEED" "$GOLDEN_DIR/metrics.master.cf" \
  RELAY_HOST=email-smtp.us-east-1.amazonaws.com \
  METRICS_PORT=09154

# The METRICS_PORT reader and responder, under this shell and awk (BusyBox in
# the image build): one reader pass over a postqueue stub that replays two
# deferred messages, then a scrape of the summary it wrote. A sleep stub ends
# the reader with TERM on its second call. The image build puts promtool on
# PATH, so its 0.0.4 parser always runs there.
check_responder_exposition() {
  _tmp=$(mktemp -d)
  mkdir "$_tmp/bin" "$_tmp/run"
  {
    printf '#!/bin/sh\n'
    printf "printf '%%s\\\\n' '%s' '%s'\n" \
      '{"queue_name": "deferred", "queue_id": "4F1A2B3C4D", "arrival_time": 1000, "sender": "app@example.com", "recipients": []}' \
      '{"queue_name": "deferred", "queue_id": "5A1A2B3C4D", "arrival_time": 2000, "sender": "app@example.com", "recipients": []}'
  } >"$_tmp/bin/postqueue"
  cat >"$_tmp/bin/sleep" <<'EOF'
#!/bin/sh
[ -e "$SLEPT" ] && kill -15 "$PPID"
: >"$SLEPT"
EOF
  printf '#!/bin/sh\necho 1\n' >"$_tmp/bin/queue-room.sh"
  chmod 755 "$_tmp/bin/postqueue" "$_tmp/bin/sleep" "$_tmp/bin/queue-room.sh"
  printf 'version=v0.0.0\npostfix_version=3.11.7\n' >"$_tmp/build-info"
  # The outer stderr only carries the shell's own "Terminated" notice.
  (env -i PATH="$_tmp/bin:$PATH" SLEPT="$_tmp/slept" timeout -k 2 20 sh "$ENTRYPOINT_DIR/metrics-reader.sh" "$_tmp/run/queue-summary" 15 \
    2>"$_tmp/reader.log" || exit $?) 2>/dev/null || :
  printf 'GET /metrics HTTP/1.1\r\nHost: relay\r\n\r\n' \
    | env -i PATH="$_tmp/bin:$PATH" sh "$ENTRYPOINT_DIR/metrics-responder.sh" "$_tmp/build-info" "$_tmp/run/queue-summary" 60 >"$_tmp/reply"
  sed '1,/^\r$/d' "$_tmp/reply" >"$_tmp/body"
  _deferred=$(awk '$1 == "smtp_relay_queue_messages{queue=\"deferred\"}" { print $2 }' "$_tmp/body")
  _age=$(awk '$1 == "smtp_relay_queue_oldest_message_age_seconds{queue=\"deferred\"}" { print $2 }' "$_tmp/body")
  _ok=$(awk '$1 == "smtp_relay_queue_scrape_ok" { print $2 }' "$_tmp/body")
  if [ "$_deferred" = 2 ] && [ "${_age:-0}" -gt 0 ] && [ "$_ok" = 1 ]; then
    pass=$((pass + 1))
  else
    printf 'FAIL responder-exposition: want 2 deferred, a positive age and scrape_ok 1, got:\n%s\nreader log:\n%s\n' \
      "$(cat "$_tmp/reply")" "$(cat "$_tmp/reader.log")" >&2
    fail=$((fail + 1))
  fi
  if command -v promtool >/dev/null 2>&1; then
    if promtool check metrics <"$_tmp/body" >&2; then
      pass=$((pass + 1))
    else
      printf 'FAIL responder-promtool: promtool check metrics rejected the exposition\n' >&2
      fail=$((fail + 1))
    fi
  else
    printf 'note: promtool is not on PATH, so the exposition parse runs only in the image build\n' >&2
  fi
  # A summary from a reader that stopped long ago must read as stale.
  { printf '1\n' && sed 1d "$_tmp/run/queue-summary"; } >"$_tmp/run/stale"
  printf 'GET /metrics HTTP/1.1\r\n\r\n' \
    | env -i PATH="$PATH" sh "$ENTRYPOINT_DIR/metrics-responder.sh" "$_tmp/build-info" "$_tmp/run/stale" 60 \
    | sed '1,/^\r$/d' >"$_tmp/stale-body"
  if grep -qx 'smtp_relay_queue_scrape_ok 0' "$_tmp/stale-body" \
    && ! grep -q '^smtp_relay_queue_messages' "$_tmp/stale-body"; then
    pass=$((pass + 1))
  else
    printf 'FAIL responder-stale: an old summary was served as fresh:\n%s\n' "$(cat "$_tmp/stale-body")" >&2
    fail=$((fail + 1))
  fi
  rm -rf "$_tmp"
}

check_responder_exposition

# --- Rejected configurations (exit 2) -------------------------------------
check_fail no-relay-host 2 \
  RELAY_HOST=

check_fail open-relay 2 \
  RELAY_HOST=smtp.example.com \
  ACCEPTED_NETWORKS=0.0.0.0/0

check_fail bad-port 2 \
  RELAY_HOST=smtp.example.com \
  RELAY_PORT=70000

for _metrics_port in 25 0025 0 65536 abc -1 '9154 ' 9154.0; do
  check_fail "metrics-port-$_metrics_port" 2 \
    RELAY_HOST=smtp.example.com \
    "METRICS_PORT=$_metrics_port"
done

check_log metrics-port-smtp 2 'METRICS_PORT must differ from 25' \
  RELAY_HOST=smtp.example.com \
  METRICS_PORT=25

# Render mode with no master.cf to extend is a runtime fault, not a setting.
check_log metrics-no-master-cf 1 'master.cf not found' \
  RELAY_HOST=smtp.example.com \
  METRICS_PORT=9154

check_fail networks-whitespace 2 \
  RELAY_HOST=smtp.example.com \
  "ACCEPTED_NETWORKS= "

check_fail networks-empty 2 \
  RELAY_HOST=smtp.example.com \
  ACCEPTED_NETWORKS=

# A well-formed entry that clears every fatal arm yet authorizes public hosts to
# relay. Warn-only by design, so the
# render must still succeed -- the warn is the operator's only signal.
check_log networks-public-range 0 'not inside private address space' \
  RELAY_HOST=smtp.example.com \
  ACCEPTED_NETWORKS=192.0.0.0/8

check_fail sasl-cleartext 2 \
  RELAY_HOST=smtp.example.com \
  RELAY_LOGIN=user \
  RELAY_PASSWORD=pass \
  SMTP_TLS_SECURITY_LEVEL=none

check_fail partial-sasl 2 \
  RELAY_HOST=smtp.example.com \
  RELAY_LOGIN=user

# SASL credential field format (issue #392). The map record is
# `<relayhost> <login>:<password>` and postmap trims only the value's ends, so
# interior spaces round-trip and a Gmail App Password must boot as issued, while
# whitespace at either end is refused because postmap would silently drop it.
check_log gmail-app-password 0 'msg="input validation passed"' \
  RELAY_HOST=smtp.gmail.com \
  RELAY_LOGIN=user@gmail.com \
  "RELAY_PASSWORD=irzm xpiz qnmq mkal"

check_log sasl-password-trailing-space 2 'RELAY_PASSWORD must not end with whitespace' \
  RELAY_HOST=smtp.example.com \
  RELAY_LOGIN=user \
  "RELAY_PASSWORD=pass "

# Leading whitespace in the password sits AFTER the colon, so it is interior to the
# map value and postmap's trim never reaches it. It boots.
check_log sasl-password-leading-space 0 'msg="input validation passed"' \
  RELAY_HOST=smtp.example.com \
  RELAY_LOGIN=user \
  "RELAY_PASSWORD= pass"

check_log sasl-login-leading-space 2 'RELAY_LOGIN must not start with whitespace' \
  RELAY_HOST=smtp.example.com \
  "RELAY_LOGIN= user" \
  RELAY_PASSWORD=pass

# ... and its mirror: the login's TRAILING whitespace is interior to the value too.
check_log sasl-login-trailing-space 0 'msg="input validation passed"' \
  RELAY_HOST=smtp.example.com \
  "RELAY_LOGIN=user " \
  RELAY_PASSWORD=pass

check_log sasl-login-colon 2 'RELAY_LOGIN must not contain a colon' \
  RELAY_HOST=smtp.example.com \
  RELAY_LOGIN=us:er \
  RELAY_PASSWORD=pass

check_fail recipients-whitespace 2 \
  RELAY_HOST=smtp.example.com \
  "RECIPIENT_RESTRICTIONS=   "

# A pattern goes in as it is, a pair of patterns too.
check_ok recipients-dual-mixed \
  RELAY_HOST=smtp.example.com \
  "RECIPIENT_RESTRICTIONS=alerts@example.com example.org /.*@example\.net/!/^noreply@/"

# A mid-token slash WITHOUT a leading slash is legal RFC 5321 atext, not
# regexp syntax: john/doe@example.com boots silently as an escaped
# address-arm literal (the golden pins the escaped \/ rendering).
check_ok recipients-address-literal-slash \
  RELAY_HOST=smtp.example.com \
  "RECIPIENT_RESTRICTIONS=john/doe@example.com"

# A .env saved on Windows ends its line in a carriage return, and a filter that
# took it into the last entry would refuse that recipient without a word.
windows_line=$(printf 'alerts@example.com ops@example.net\r')
check_log recipients-carriage-return 0 'it is left out" entry="ops@example.net' \
  RELAY_HOST=smtp.example.com \
  "RECIPIENT_RESTRICTIONS=$windows_line"
check_ok recipients-carriage-return \
  RELAY_HOST=smtp.example.com \
  "RECIPIENT_RESTRICTIONS=$windows_line"

# With no entry left, all mail would be refused.
check_log recipients-all-never-match 2 'no entry of RECIPIENT_RESTRICTIONS can be used' \
  RELAY_HOST=smtp.example.com \
  RECIPIENT_RESTRICTIONS=.example.com

check_fail bad-tls-level 2 \
  RELAY_HOST=smtp.example.com \
  SMTP_TLS_SECURITY_LEVEL=bogus

# RELAY_PORT=465 is implicit TLS (wrappermode); a disabled or opportunistic
# TLS level contradicts that contract and must be rejected.
check_fail implicit-tls-none 2 \
  RELAY_HOST=smtp.example.com \
  RELAY_PORT=465 \
  SMTP_TLS_SECURITY_LEVEL=none

check_fail implicit-tls-may 2 \
  RELAY_HOST=smtp.example.com \
  RELAY_PORT=465 \
  SMTP_TLS_SECURITY_LEVEL=may

# dane is opportunistic-family: without usable TLSA records it degrades to
# may, which wrappermode cannot satisfy (Postfix requires encrypt or
# stronger for implicit TLS).
check_fail implicit-tls-dane 2 \
  RELAY_HOST=smtp.example.com \
  RELAY_PORT=465 \
  SMTP_TLS_SECURITY_LEVEL=dane

# The fingerprint-family vars are both-or-neither with level=fingerprint
# (mirrors the RELAY_LOGIN/RELAY_PASSWORD contract): a fingerprint level
# without a match can never deliver; a match or an explicit digest at any
# other level is a silently-ignored trust anchor.
check_fail fingerprint-no-match 2 \
  RELAY_HOST=smtp.example.com \
  SMTP_TLS_SECURITY_LEVEL=fingerprint

check_fail fingerprint-whitespace-match 2 \
  RELAY_HOST=smtp.example.com \
  SMTP_TLS_SECURITY_LEVEL=fingerprint \
  "SMTP_TLS_FINGERPRINT_CERT_MATCH= "

check_fail fingerprint-match-wrong-level 2 \
  RELAY_HOST=smtp.example.com \
  SMTP_TLS_SECURITY_LEVEL=secure \
  "SMTP_TLS_FINGERPRINT_CERT_MATCH=00:11:22:33:44:55:66:77:88:99:aa:bb:cc:dd:ee:ff:00:11:22:33:44:55:66:77:88:99:aa:bb:cc:dd:ee:ff"

# Explicit digest at a non-fingerprint level (the level defaults to secure).
check_fail fingerprint-digest-wrong-level 2 \
  RELAY_HOST=smtp.example.com \
  SMTP_TLS_FINGERPRINT_DIGEST=sha256

# Wrong pair count for sha256 (32 pairs required): a deterministic
# never-match token is fatal, not a warn.
check_fail fingerprint-bad-token 2 \
  RELAY_HOST=smtp.example.com \
  SMTP_TLS_SECURITY_LEVEL=fingerprint \
  SMTP_TLS_FINGERPRINT_CERT_MATCH=de:ad:be:ef

# md5/sha1 digests are rejected (collision-weak; sha256/sha512 only).
check_fail fingerprint-md5-digest 2 \
  RELAY_HOST=smtp.example.com \
  SMTP_TLS_SECURITY_LEVEL=fingerprint \
  SMTP_TLS_FINGERPRINT_CERT_MATCH=00:11:22:33:44:55:66:77:88:99:aa:bb:cc:dd:ee:ff \
  SMTP_TLS_FINGERPRINT_DIGEST=md5

# The inbound cert/key pair is both-or-neither (mirrors the RELAY_LOGIN/
# RELAY_PASSWORD contract): half a pair can never negotiate STARTTLS.
check_fail smtpd-tls-key-only 2 \
  RELAY_HOST=smtp.example.com \
  SMTPD_TLS_KEY_FILE=/certs/smtpd.key

# An inbound level without the cert pair renders no smtpd_tls_* lines at
# all — a trust config that silently does nothing is a misconfiguration
# (same posture as SMTP_TLS_FINGERPRINT_DIGEST at a non-fingerprint level).
check_fail smtpd-tls-level-without-certs 2 \
  RELAY_HOST=smtp.example.com \
  SMTPD_TLS_SECURITY_LEVEL=may

# The inbound level is allowlisted to may/encrypt; cleartext is expressed
# by leaving the pair unset, not by a level value.
check_fail smtpd-tls-bad-level 2 \
  RELAY_HOST=smtp.example.com \
  SMTPD_TLS_CERT_FILE=/certs/smtpd.pem \
  SMTPD_TLS_KEY_FILE=/certs/smtpd.key \
  SMTPD_TLS_SECURITY_LEVEL=secure

check_fail relay-host-bracket-port 2 \
  "RELAY_HOST=[2001:db8::1]:587"

check_fail relay-host-unbalanced-bracket 2 \
  "RELAY_HOST=[2001:db8::1"

check_fail relay-host-empty-brackets 2 \
  "RELAY_HOST=[]"

check_fail relay-host-inner-bracket 2 \
  "RELAY_HOST=[2001:db8::1]:587]"

check_log relay-host-port 2 'RELAY_HOST names a port; put it into RELAY_PORT' \
  RELAY_HOST=smtp.example.com:587

check_fail relay-host-port-in-brackets 2 \
  "RELAY_HOST=[smtp.example.com:587]"

# --- sanitize_token regression ---------------------------------------------
# The golden harness only diffs rendered files and asserts exit codes; there
# is no stderr-log assertion mechanism, so exercise the log-only sanitizer
# directly by sourcing validate.sh in a subshell.
# check_sanitize NAME INPUT EXPECTED
check_sanitize() {
  _name=$1
  _got=$(
    # shellcheck source-path=SCRIPTDIR
    # shellcheck source=../validate.sh
    . "$ENTRYPOINT_DIR/validate.sh"
    sanitize_token "$2"
  )
  if [ "$_got" = "$3" ]; then
    pass=$((pass + 1))
  else
    printf 'FAIL %s: sanitize_token produced "%s", expected "%s"\n' "$_name" "$_got" "$3" >&2
    fail=$((fail + 1))
  fi
}

# Control bytes (CR, VT) must be stripped so a rejection log line stays a
# single parseable logfmt record.
check_sanitize control-bytes "$(printf 'bad\r\vnet/24')" 'badnet/24'

# The 512-byte cap must truncate and append the literal [truncated] marker
# so a hostile oversized value cannot flood a single log line.
check_sanitize truncation "$(printf '%0600d' 0)" "$(printf '%0512d' 0)[truncated]"

# --- Summary --------------------------------------------------------------
printf 'render-test: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]

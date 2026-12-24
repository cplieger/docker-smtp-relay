#!/usr/bin/env bash
# validate_smtpd_tls_files(): a TLS key everyone can read is one warning with its
# fix, and one only its owner or group can read logs nothing.

# Lint:
#   SC2015: lib.sh's ok/no return 0, so `[ c ] && ok || no` cannot misfire.
#   SC2034: the extracted function reads MODE and the SMTPD_TLS_* variables.
# shellcheck disable=SC2015,SC2034
set -u

# shellcheck source-path=SCRIPTDIR
. "$(dirname -- "$0")/lib.sh"
new_workdir >/dev/null

load_function validate_smtpd_tls_files
sanitize_token() { printf '%s' "$1"; }

MODE=run
SMTPD_TLS_CERT_FILE=$WORK/cert.pem
SMTPD_TLS_KEY_FILE=$WORK/key.pem
printf 'BEGIN CERTIFICATE\n' >"$SMTPD_TLS_CERT_FILE"
printf 'PRIVATE KEY\n' >"$SMTPD_TLS_KEY_FILE"

for want in '600 0' '640 0' '644 1' '604 1'; do
  mode=${want% *} want=${want#* }
  chmod "$mode" "$SMTPD_TLS_KEY_FILE"
  log=$(validate_smtpd_tls_files 2>&1)
  got=$(printf '%s' "$log" | grep -c 'msg="everyone can read the inbound TLS key file".*hint="run chmod o= on it"')
  [ "$got" -eq "$want" ] && { [ "$want" -eq 1 ] || [ -z "$log" ]; } \
    && ok "a key at mode $mode logs $want warnings" \
    || no "a key at mode $mode logs $want warnings" "got: $log"
done

# A renewal tool's link (certbot's live/ folder) is judged by the key it names.
chmod 640 "$SMTPD_TLS_KEY_FILE"
ln -s key.pem "$WORK/link.pem"
SMTPD_TLS_KEY_FILE=$WORK/link.pem
log=$(validate_smtpd_tls_files 2>&1)
[ -z "$log" ] && ok "a link to a key at mode 640 logs nothing" || no "a link to a key at mode 640" "got: $log"

report

#!/usr/bin/env bash
# load_relay_password(): RELAY_PASSWORD_FILE decides alone once it is set, the
# password is what the file holds less one line ending, and no refusal shows the
# value or the path, which a mistake can fill with the password.

# Lint:
#   SC2015: lib.sh's ok/no return 0, so `[ c ] && ok || no` cannot misfire.
#   SC2034: the extracted function reads MODE and the RELAY_PASSWORD_* variables.
# shellcheck disable=SC2015,SC2034
set -u

# shellcheck source-path=SCRIPTDIR
. "$(dirname -- "$0")/lib.sh"
new_workdir >/dev/null

load_function warn_public_file
load_function load_relay_password
sanitize_token() { printf '%s' "$1"; }
umask 077

FILE=$WORK/secretpath

# load -- runs the function; sets RC, LOG and GOT, the password with an x behind it.
load() {
  RC=0
  GOT=$(
    load_relay_password 2>"$WORK/log"
    printf '%sx' "$RELAY_PASSWORD"
  ) || RC=$?
  LOG=$(cat "$WORK/log")
}

MODE=run
RELAY_PASSWORD=from-env
unset RELAY_PASSWORD_FILE
load
[ "$RC$GOT$LOG" = '0from-envx' ] && ok 'without the file the variable stays' || no 'without the file the variable stays' "rc=$RC got=$GOT log=$LOG"

RELAY_PASSWORD=''
RELAY_PASSWORD_FILE=$FILE
# shellcheck disable=SC1003
while IFS='|' read -r name content want; do
  # shellcheck disable=SC2059
  printf "$content" >"$FILE"
  want=$(printf "%bx" "$want")
  load
  [ "$RC" -eq 0 ] && [ "$GOT" = "$want" ] && [ -z "$LOG" ] && ok "$name" || no "$name" "rc=$RC got=$GOT log=$LOG"
done <<'CASES'
a file without a line ending|wxyz abcd|wxyz abcd
one line ending is the file's|wxyz abcd\n|wxyz abcd
a Windows line ending is the file's|wxyz abcd\r\n|wxyz abcd
a leading space is the password's| wxyz| wxyz
a percent sign and a backslash are the password's|50%% a\\\\b\n|50% a\\\\b
CASES

printf 'filepass' >"$FILE"
RELAY_PASSWORD=envpass
load
[ "$RC$GOT" = '0filepassx' ] && printf '%s' "$LOG" | grep -q 'level=warn msg="RELAY_PASSWORD is ignored' \
  && ok 'the file wins over the variable, with a warning' || no 'the file wins over the variable' "rc=$RC got=$GOT log=$LOG"

RELAY_PASSWORD=''
for want in '600 0' '640 0' '644 1' '604 1'; do
  mode=${want% *} want=${want#* }
  chmod "$mode" "$FILE"
  load
  got=$(printf '%s' "$LOG" | grep -c 'level=warn msg="everyone can read the password file".*hint="run chmod o= on it"')
  [ "$RC$GOT" = '0filepassx' ] && [ "$got" -eq "$want" ] && { [ "$want" -eq 1 ] || [ -z "$LOG" ]; } \
    && ok "a password file at mode $mode logs $want warnings" || no "a password file at mode $mode logs $want warnings" "rc=$RC got=$GOT log=$LOG"
done
chmod 600 "$FILE"
RELAY_PASSWORD=envpass

# refused NAME WANT -- the start stops with WANT and shows neither path nor value,
# also when RELAY_PASSWORD would have done.
refused() {
  load
  [ "$RC" -eq 2 ] && printf '%s' "$LOG" | grep -q "level=error msg=\"$2" \
    && ! printf '%s' "$LOG" | grep -q 'secretpath\|envpass' \
    && ok "$1" || no "$1" "rc=$RC log=$LOG"
}

for content in 'wxyz\n\n' 'wxyz\nabcd\n' 'wxyz ' 'wxyz\r'; do
  # shellcheck disable=SC2059
  printf "$content" >"$FILE"
  refused "a file with '$content' stops the start" 'the file RELAY_PASSWORD_FILE names must hold the password alone'
done
printf ' \n\n' >"$FILE"
refused 'a blank file stops the start' 'the file RELAY_PASSWORD_FILE names is blank'
printf 'a\000b\000' >"$FILE"
refused 'a UTF-16 file stops the start' 'the file RELAY_PASSWORD_FILE names is not plain text'
head -c 5000 /dev/zero | tr '\000' a >"$FILE"
refused 'a file far too large stops the start' 'the file RELAY_PASSWORD_FILE names is larger than 4096 bytes'
rm "$FILE"
refused 'a missing file stops the start' 'RELAY_PASSWORD_FILE does not name a readable file'
mkdir "$FILE"
refused 'a folder stops the start' 'RELAY_PASSWORD_FILE does not name a readable file'
RELAY_PASSWORD_FILE=' '
refused 'a blank name stops the start' 'RELAY_PASSWORD_FILE is set and names no file'

MODE=render
RELAY_PASSWORD_FILE=$WORK/absent
RELAY_PASSWORD=''
load
[ "$RC" -eq 0 ] && [ "$GOT" != x ] && [ -z "$LOG" ] && ok 'render needs no mounted file' || no 'render needs no mounted file' "rc=$RC got=$GOT log=$LOG"

report

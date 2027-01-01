#!/usr/bin/env bash
# healthcheck.sh and queue-room.sh: what turns the container unhealthy, and the
# reason it prints.
# nc, postconf, postlog and stat are stubs, since they leave the shell; the write into the
# queue folder is real. tests/image-test.sh runs the script beside a Postfix that
# really refuses mail for want of space.
# shellcheck disable=SC2015
set -u

# shellcheck source-path=SCRIPTDIR
. "$(dirname -- "$0")/lib.sh"
new_workdir >/dev/null

SCRIPT="${HEALTHCHECK:-$REPO_ROOT/healthcheck.sh}"
[ -f "$SCRIPT" ] || {
  printf 'harness error: missing %s\n' "$SCRIPT" >&2
  exit 1
}

STUB="$WORK/stub"
mkdir -p "$STUB" "$WORK/queue"
cat >"$STUB/nc" <<'EOF'
#!/bin/sh
[ "$*" = '-w 3 127.0.0.1 25' ] || { echo "nc: unexpected $*" >&2; exit 64; }
[ -z "$(cat)" ] || { echo 'nc: the probe sent something' >&2; exit 64; }
printf '%s\r\n' "$BANNER"
EOF
cat >"$STUB/postconf" <<'EOF'
#!/bin/sh
case $* in
  '-h queue_directory') printf '%s\n' "$QUEUE" ;;
  '-h queue_directory message_size_limit') printf '%s\n%s\n' "$QUEUE" "$LIMIT" ;;
  *) echo "postconf: unexpected $*" >&2 && exit 64 ;;
esac
EOF
cat >"$STUB/stat" <<'EOF'
#!/bin/sh
[ "$*" = "-f -c %a %S $QUEUE" ] || { echo "stat: unexpected $*" >&2; exit 64; }
printf '%s 1024\n' "$FREE"
EOF
cat >"$STUB/postlog" <<'EOF'
#!/bin/sh
[ "$1 $2 $3 $4 $5 $#" = '-i -p error -t postfix/healthcheck 6' ] || exit 64
echo 'postlog: error: its copy on standard error' >&2
echo 'its line, when it reaches no Postfix'
printf '%s\n' "$6" >>"$LOGGED"
EOF
chmod +x "$STUB/nc" "$STUB/postconf" "$STUB/postlog" "$STUB/stat"
cp "${QUEUE_ROOM:-$REPO_ROOT/queue-room.sh}" "$STUB/queue-room.sh"

# probe WANT_RC WANT_OUTPUT WHY -- runs the script with the variables of the caller.
# What it says of the queue stands in the log too, and nothing else does.
probe() {
  local out rc=0 logged=''
  : >"$WORK/logged"
  case $2 in *'mail queue in'*) logged=$2 ;; esac
  out=$(PATH="$STUB:$PATH" LOGGED="$WORK/logged" BANNER="$banner" QUEUE="$queue" LIMIT="$limit" FREE="$free" sh "$SCRIPT" 2>&1) || rc=$?
  [ "$rc" -eq "$1" ] && [ "$out" = "$2" ] && [ "$(cat "$WORK/logged")" = "$logged" ] && ok "$3" \
    || no "$3" "exit $rc, said: $out, logged: $(cat "$WORK/logged")"
}

good() {
  banner='220 relay ESMTP Postfix' queue="$WORK/queue" limit=10240000 free=15001
}

good
probe 0 '' 'a Postfix that greets and has room is healthy'
[ -z "$(ls -A "$WORK/queue")" ] && ok 'the probe leaves nothing in the queue' || no 'the probe leaves nothing in the queue' "$(ls -A "$WORK/queue")"

good
banner='421 relay Error: too many connections'
probe 1 'Postfix does not answer on port 25' 'any other greeting is unhealthy'
banner=''
probe 1 'Postfix does not answer on port 25' 'no greeting is unhealthy'

# 10240000 bytes times 1.5 are exactly 15000 KB, where Postfix refuses.
good
free=15000
probe 1 "the disk of the mail queue in $WORK/queue has too little room, so Postfix refuses every message" 'the space at which Postfix refuses is unhealthy'
limit=10239999
probe 0 '' 'one byte less to take, and the same space is enough'
limit=010240000
probe 1 "the disk of the mail queue in $WORK/queue has too little room, so Postfix refuses every message" 'a limit that begins with 0 is no octal number'
good
free=''
probe 1 "the room on the disk of the mail queue in $WORK/queue cannot be read" 'an answer without a number is unhealthy'
good
free=99999999999
limit=104857600
probe 0 '' 'a disk of 100 TB does not overflow the sum'

# The mount that counts is the longest on the path of the queue, not one beside it.
good
export MOUNTS="$WORK/mounts"
printf 'x / overlay rw 0 0\nx %s ext4 ro,relatime 0 0\n' "$WORK/queue" >"$MOUNTS"
probe 1 "the disk of the mail queue in $WORK/queue is read-only, so Postfix takes no message" 'a disk that turned read-only is unhealthy'
for flag in emergency_ro shutdown; do
  printf 'x %s ext4 rw,relatime,%s 0 0\n' "$WORK/queue" "$flag" >"$MOUNTS"
  probe 1 "the disk of the mail queue in $WORK/queue is read-only, so Postfix takes no message" "a disk that newer Linux calls $flag is unhealthy"
done
printf 'x / overlay ro 0 0\nx %s ext4 rw,errors=remount-ro 0 0\nx %s ext4 ro 0 0\nx %s ext4 ro 0 0\n' "$WORK/queue" "$WORK/queue2" "$WORK/queue/x" >"$MOUNTS"
probe 0 '' 'read-only mounts above, beside and below the queue change nothing'
printf 'x / overlay ro 0 0\n' >"$MOUNTS"
probe 1 "the disk of the mail queue in $WORK/queue is read-only, so Postfix takes no message" 'a queue without a mount of its own counts by the one it lies on'
unset MOUNTS

good
free=0
queue="$WORK/gone"
probe 1 "the disk of the mail queue in $WORK/gone has too little room, so Postfix refuses every message" 'a full disk that also refuses the write is called full'
good
queue="$WORK/gone"
probe 1 "the mail queue in $WORK/gone cannot be written" 'a queue folder that is gone is unhealthy'

report

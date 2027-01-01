#!/bin/sh
# Docker's healthcheck: Postfix greets on port 25, and its queue can take a
# message. A failure prints its reason, which `docker inspect` shows.
set -u

fail() {
  printf '%s\n' "$1"
  exit 1
}

# Nothing is sent: a command before the greeting is a protocol error.
nc -w 3 127.0.0.1 25 </dev/null | grep -q '^220 ' || fail 'Postfix does not answer on port 25'

settings=$(postconf -h queue_directory message_size_limit) || fail 'the settings of Postfix cannot be read'
queue=${settings%%"
"*}
limit=${settings##*"
"}

# A folder that is gone, or a disk that turned read-only.
if ! { printf '%s' x >"$queue/.healthcheck"; } 2>/dev/null; then
  fail "the mail queue in $queue cannot be written"
fi
rm -f "$queue/.healthcheck"

# Postfix's own test before it takes a message: below it, each sender gets
# "452 Insufficient system storage" (smtpd_check_size).
free=$(df -P -k "$queue" | awk 'NR == 2 { print $4 }')
case $free in
  '' | *[!0-9]*) fail "the free space of $queue cannot be read" ;;
esac
[ $((free * 1024 * 2)) -gt $((limit * 3)) ] \
  || fail "the mail queue in $queue has too little space, so every message is refused"

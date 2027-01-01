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

queue=$(postconf -h queue_directory) || fail 'the settings of Postfix cannot be read'
# The room first: on a full disk the write below can fail too.
case $(queue-room.sh 2>/dev/null) in
  1) ;;
  0) fail "the disk of the mail queue in $queue has too little room, so Postfix refuses every message" ;;
  *) fail "the room on the disk of the mail queue in $queue cannot be read" ;;
esac

# A disk that turned read-only, or a folder that is gone.
if ! { printf '%s' x >"$queue/.healthcheck"; } 2>/dev/null; then
  fail "the mail queue in $queue cannot be written"
fi
rm -f "$queue/.healthcheck"

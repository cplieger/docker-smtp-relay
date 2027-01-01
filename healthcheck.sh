#!/bin/sh
# Docker's healthcheck: Postfix greets on port 25, and its queue can take a
# message. A failure prints its reason, which `docker inspect` shows.
set -u

fail() {
  printf '%s\n' "$1"
  exit 1
}

# Into the container's log as well, where SmtpRelayQueueFull of alerts/logql.yaml
# reads it: Postfix itself says nothing until somebody sends. Docker lets no exec
# write to the log, and Postfix's own logger does.
queue_fail() {
  postlog -i -p error -t postfix/healthcheck "$1" >/dev/null 2>&1
  fail "$1"
}

# Nothing is sent: a command before the greeting is a protocol error.
nc -w 3 127.0.0.1 25 </dev/null | grep -q '^220 ' || fail 'Postfix does not answer on port 25'

queue=$(postconf -h queue_directory) || fail 'the settings of Postfix cannot be read'
# The room first: on a full disk the write below can fail too.
case $(queue-room.sh 2>/dev/null) in
  1) ;;
  0) queue_fail "the disk of the mail queue in $queue has too little room, so Postfix refuses every message" ;;
  read-only) queue_fail "the disk of the mail queue in $queue is read-only, so Postfix takes no message" ;;
  *) queue_fail "the room on the disk of the mail queue in $queue cannot be read" ;;
esac

# What the list of mounts does not say, such as a right that is missing.
if ! { printf '%s' x >"$queue/.healthcheck"; } 2>/dev/null; then
  queue_fail "the mail queue in $queue cannot be written"
fi
rm -f "$queue/.healthcheck"

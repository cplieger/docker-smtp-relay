#!/bin/sh
# Prints 1 while the disk of the mail queue has the room Postfix asks for before
# it takes a message (its smtpd_check_size), else 0: each sender gets "452
# Insufficient system storage" then. Prints "read-only" for a disk that turned so,
# and nothing when it cannot tell.
# healthcheck.sh and metrics-responder.sh read it.
set -eu
# spawn(8) gives the metrics page /usr/bin and /bin alone, and postconf is in sbin.
PATH=$PATH:/usr/sbin:/sbin

settings=$(postconf -h queue_directory message_size_limit)
queue=${settings%%"
"*}
limit=${settings##*"
"}
# The mount that holds the queue is the longest one on its path. After a fault ext4
# says "ro" up to Linux 6.11, and "emergency_ro" or "shutdown" from 6.15 on. Between
# them it says nothing, and the write of healthcheck.sh alone tells. MOUNTS is for
# the tests.
if awk -v queue="$queue" '
  (index(queue "/", $2 "/") == 1 || $2 == "/") && length($2) >= length(at) { at = $2; flags = "," $4 "," }
  END { exit flags !~ /,(ro|emergency_ro|shutdown),/ }' "${MOUNTS:-/proc/self/mounts}"; then
  echo read-only
  exit
fi
# stat and not df, whose line a name with a space shifts. awk and not the shell,
# which reads a limit that begins with 0 as octal.
stat -f -c '%a %S' "$queue" | awk -v limit="$limit" '
  /^[0-9]+ [0-9]+$/ { print ($1 * $2 * 2 > limit * 3) ? 1 : 0 }'

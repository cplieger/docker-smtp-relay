#!/bin/sh
# Prints 1 while the disk of the mail queue has the room Postfix asks for before
# it takes a message (its smtpd_check_size), else 0: each sender gets "452
# Insufficient system storage" then. Prints nothing when it cannot tell.
# healthcheck.sh and metrics-responder.sh read it.
set -eu
# spawn(8) gives the metrics page /usr/bin and /bin alone, and postconf is in sbin.
PATH=$PATH:/usr/sbin:/sbin

settings=$(postconf -h queue_directory message_size_limit)
queue=${settings%%"
"*}
limit=${settings##*"
"}
# stat and not df, whose line a name with a space shifts. awk and not the shell,
# which reads a limit that begins with 0 as octal.
stat -f -c '%a %S' "$queue" | awk -v limit="$limit" '
  /^[0-9]+ [0-9]+$/ { print ($1 * $2 * 2 > limit * 3) ? 1 : 0 }'

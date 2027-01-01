#!/usr/bin/env bash
# Who can send mail over IPv6 through a published port, on this machine's Docker,
# what a renewed certificate does, and what Postfix says about wrong settings.
# Usage: tests/image-test.sh [IMAGE] (default: docker-smtp-relay:smoke). While it
# runs, port 18025 is open on every address of the machine.
#
# A Docker network in routed mode stands in for the LAN, because a container in it
# calls out from its own address, as a device does. No message leaves the
# machine, because relay.invalid never resolves.
set -euo pipefail
cd "$(dirname "$0")/.."

IMAGE="${1:-docker-smtp-relay:smoke}"
ID="smoke-smtp-relay-ipv6-$$"
PORT=18025
LAN6=2001:db8:25::

cleanup() {
  local rc=$?
  if [ "$rc" -ne 0 ]; then
    docker logs "$ID" 2>&1 | tail -40 >&2 || true
  fi
  docker rm -f "$ID" >/dev/null 2>&1 || true
  docker network rm "$ID-lan" "$ID-v4" "${ID}_mail" >/dev/null 2>&1 || true
  docker volume rm "${ID}_$ID-spool" >/dev/null 2>&1 || true
  rm -rf "${certs:-}" "${work:-}"
}
trap 'exit 143' TERM HUP
trap cleanup EXIT

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

# start_relay NETWORK DOCKER_ARG... -- a fresh relay that takes mail.
start_relay() {
  docker rm -f "$ID" >/dev/null 2>&1 || true
  docker run -d --name "$ID" --network "$1" -e RELAY_HOST=relay.invalid -e STARTUP_PROBE=false \
    "${@:2}" "$IMAGE" >/dev/null
  ready
}

# ready -- waits until the relay takes mail.
ready() {
  for _ in $(seq 1 30); do
    if grep -q 'daemon started' <<<"$(docker logs "$ID" 2>&1)"; then
      return 0
    fi
    sleep 1
  done
  fail 'the relay was not ready within 30s'
}

# answer FROM TARGET -- what the device with LAN address FROM gets when it hands
# TARGET a message. BusyBox's sendmail exits 0 for a refused recipient too, so
# its words decide.
answer() {
  local said
  said=$(docker run --rm --network "$ID-lan" --ip6 "$1" --entrypoint sh "$IMAGE" -c \
    'printf "Subject: probe\r\n\r\nprobe\r\n" | busybox timeout 20 busybox sendmail -f probe@example.invalid -S "$1" probe@example.invalid' \
    sh "$2" 2>&1) || said=${said:-no answer}
  case $said in
    '') printf 'accepted' ;;
    *'Bad recipient'*) printf 'refused' ;;
    *'Connection refused'*) printf 'closed' ;;
    *) printf '%s' "$said" ;;
  esac
}

# expect WANT FROM TARGET WHY -- fails with WHY on any other answer.
expect() {
  local got
  got=$(answer "$2" "$3")
  printf 'from %s to %s: %s\n' "$2" "$3" "$got"
  [ "$got" = "$1" ] || fail "$4"
}

docker network create --ipv6 --subnet "$LAN6/64" \
  -o com.docker.network.bridge.gateway_mode_ipv4=routed \
  -o com.docker.network.bridge.gateway_mode_ipv6=routed "$ID-lan" >/dev/null
docker network create --ipv6=false "$ID-v4" >/dev/null
lan4=$(docker network inspect -f '{{range .IPAM.Config}}{{println .Gateway}}{{end}}' "$ID-lan" | grep -F .)

# The example itself, on another port: Docker passes each caller's own address on,
# so ACCEPTED_NETWORKS decides, over IPv4 and IPv6.
port=$(sed -n 's/^      - "\(.*25:25\)"$/\1/p' compose.yaml)
[ -n "$port" ] || fail 'compose.yaml publishes no port 25'
example=$(sed -n '/^services:/,$p' compose.yaml)
[ "$(sed -n '/^services:/,/^```$/p' README.md | sed '$d')" = "$example" ] || fail "the README's copy of the example differs from compose.yaml"
lan=$(docker network inspect -f '{{range .IPAM.Config}}{{println .Subnet}}{{end}}' "$ID-lan" | grep -F .)
work=$(mktemp -d)
sed -e "s#^    image: .*#    image: $IMAGE#" -e "s#^    container_name: .*#    container_name: $ID#" \
  -e "s#^      RELAY_HOST: .*#      RELAY_HOST: relay.invalid#" -e "s#${port}\"\$#${port/%25:25/$PORT:25}\"#" \
  -e "s#^\(      ACCEPTED_NETWORKS: \".*\)\"\$#\1 $lan ${LAN6}a\"#" -e "s#/path/to/smtp-relay-spool#$ID-spool#" \
  compose.yaml >"$work/compose.yaml"
printf 'volumes:\n  %s-spool:\n' "$ID" >>"$work/compose.yaml"
printf 'RELAY_LOGIN=made-up\nRELAY_PASSWORD=made-up\n' >"$work/.env"
docker compose -p "$ID" -f "$work/compose.yaml" up -d >/dev/null 2>&1 || fail 'docker compose does not start the example'
ready
expect accepted "${LAN6}a" "$lan4:$PORT" 'the example takes no mail over IPv4'
expect accepted "${LAN6}a" "[${LAN6}1]:$PORT" \
  'a device whose IPv6 address is in ACCEPTED_NETWORKS cannot send'
expect refused "${LAN6}b" "[${LAN6}1]:$PORT" \
  'the relay does not refuse a caller whose IPv6 address is not in ACCEPTED_NETWORKS'
grep -qF "[${LAN6}b]" <<<"$(docker logs "$ID" 2>&1)" || fail "the log does not show the refused caller's own address"
docker compose -p "$ID" -f "$work/compose.yaml" down -v >/dev/null 2>&1

# Whoever copies the service without its network starts nothing.
sed -i '/^networks:/,/enable_ipv6/d' "$work/compose.yaml"
if said=$(docker compose -p "$ID" -f "$work/compose.yaml" config 2>&1); then
  fail 'docker compose takes the service of the example without its network'
fi
grep -qF 'undefined network' <<<"$said" || fail "docker compose refuses the service for another reason: $said"

# Why the network matters: on one without IPv6 a stranger comes from the gateway,
# which the image's own list holds. If this ever turns, the pages can say less.
start_relay "$ID-v4" -p "$PORT:25"
expect accepted "${LAN6}b" "[${LAN6}1]:$PORT" \
  'Docker no longer hides an IPv6 caller on a network without IPv6: correct docs/hardening.md "IPv6" and the example'

# The form for a Docker older than 27.
grep -qF -- '"0.0.0.0:25:25"' docs/hardening.md || fail 'docs/hardening.md no longer names the port for IPv4 alone'
start_relay "$ID-v4" -p "0.0.0.0:$PORT:25"
expect accepted "${LAN6}a" "$lan4:$PORT" \
  'the form for IPv4 takes no mail over IPv4, so its silence over IPv6 proves nothing'
expect closed "${LAN6}a" "[${LAN6}1]:$PORT" 'the form for IPv4 answers over IPv6'

# A renewed certificate, laid out as certbot does: live/ holds links into
# archive/, and a renewal turns them to the next file. Postfix reads the files in
# each new process for port 25, and a process ends after 100 connections.
certs=$(mktemp -d)
make_cert() {
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 2 -subj "/CN=mail.invalid" \
    -keyout "$certs/archive/mail/privkey$1.pem" -out "$certs/archive/mail/fullchain$1.pem" 2>/dev/null
  ln -sfn "../../archive/mail/privkey$1.pem" "$certs/live/mail/privkey.pem"
  ln -sfn "../../archive/mail/fullchain$1.pem" "$certs/live/mail/fullchain.pem"
}
serial() { openssl x509 -noout -serial; }
offered() {
  openssl s_client -starttls smtp -connect "127.0.0.1:$PORT" </dev/null 2>/dev/null | serial
}
mkdir -p "$certs/archive/mail" "$certs/live/mail"
chmod 755 "$certs"
make_cert 1
start_relay "$ID-v4" -p "127.0.0.1:$PORT:25" -v "$certs:/etc/letsencrypt:ro" \
  -e SMTPD_TLS_CERT_FILE=/etc/letsencrypt/live/mail/fullchain.pem \
  -e SMTPD_TLS_KEY_FILE=/etc/letsencrypt/live/mail/privkey.pem
first=$(serial <"$certs/archive/mail/fullchain1.pem")
[ -n "$first" ] && [ "$(offered)" = "$first" ] || fail 'the relay does not offer the mounted certificate'
make_cert 2
second=$(serial <"$certs/archive/mail/fullchain2.pem")
[ -n "$second" ] && [ "$second" != "$first" ] || fail 'the test made no second certificate'
for _ in $(seq 1 300); do
  got=$(offered) || continue
  [ "$got" = "$second" ] && break
done
[ "$got" = "$second" ] || fail 'the relay still offers the old certificate 300 connections after a renewal'

# refused WANT DOCKER_ARG... -- the start ends with 2 and WANT in the log.
refused() {
  local rc
  docker rm -f "$ID" >/dev/null 2>&1 || true
  docker run -d --name "$ID" -e RELAY_HOST=relay.invalid "${@:2}" "$IMAGE" >/dev/null
  rc=$(timeout 30 docker wait "$ID") || rc='none within 30s'
  if [ "$rc" != 2 ] || ! grep -qF -- "$1" <<<"$(docker logs "$ID" 2>&1)"; then
    fail "the start with ${*:2} ends with $rc, want 2 and \"$1\""
  fi
  printf 'refused: %s\n' "${*:2}"
}

# Only live/ is mounted: the links lead nowhere, and the start says so.
refused 'is a link whose target is not in the container' -v "$certs/live:/etc/letsencrypt/live:ro" \
  -e SMTPD_TLS_CERT_FILE=/etc/letsencrypt/live/mail/fullchain.pem \
  -e SMTPD_TLS_KEY_FILE=/etc/letsencrypt/live/mail/privkey.pem

# Postfix's own words about a network and a pattern.
refused 'perhaps you should use 192.168.1.0/24 instead' -e 'ACCEPTED_NETWORKS=10.0.0.0/8 192.168.1.5/24'
refused 'bad network value in 192.168.010.0/24' -e ACCEPTED_NETWORKS=192.168.010.0/24
refused 'bad network value in fd00::/8/9' -e ACCEPTED_NETWORKS=fd00::/8/9
refused 'bad mask length in 10.0.0.0/33' -e ACCEPTED_NETWORKS=10.0.0.0/33
everybody='probably lets everybody through'
for pattern in '/.*/' '/@/' '/alerts@example\.com|/' '/a||b/' '/[A-Z]/' '/.*/!/^noreply@/' '/.*/!/\.invalid$/'; do
  refused "$everybody" -e "RECIPIENT_RESTRICTIONS=ops@example.com $pattern"
done
refused 'no entry of RECIPIENT_RESTRICTIONS can be used' -e 'RECIPIENT_RESTRICTIONS=/[/ /a/z /open // /x/!//'

# A list with good entries starts on those. Single addresses need no prefix.
start_relay "$ID-v4" -e 'ACCEPTED_NETWORKS=10.0.0.0/8 192.168.5.5 fd00::5 fd00::/64 [fd00:1::]/64' \
  -e 'RECIPIENT_RESTRICTIONS=ops@example.com .example.org /[A-Z]/i /(open/ /.*@example\.net$/!/^noreply@/ /\.test$/'
log=$(docker logs "$ID" 2>&1)
for want in 'it is left out" entry=".example.org"' 'line 4: Missing' 'recipient filtering configured" rules=4'; do
  grep -qF -- "$want" <<<"$log" || fail "the start does not log '$want'"
done
for address in ops@example.com:OK OPS@EXAMPLE.COM:OK ops@example.org:REJECT Ann@example.org:OK ann@example.net:OK noreply@example.net:REJECT ops@lab.test:OK; do
  [ "$(docker exec "$ID" postmap -q "${address%:*}" regexp:/etc/postfix/recipient_access)" = "${address#*:}" ] \
    || fail "the filter does not answer $address"
done
printf 'the recipient filter lets the listed recipients through\n'

# A disk that is nearly full: Postfix greets and refuses every message, the
# container shows unhealthy, and the log has the line SmtpRelayQueueFull reads.
start_relay "$ID-v4"
docker exec "$ID" healthcheck.sh || fail 'the healthcheck fails beside a relay with room'
start_relay "$ID-v4" --tmpfs /var/spool/postfix:size=12m --health-interval=1s --health-retries=1 --health-start-period=0s \
  -e METRICS_PORT=9154
said=$(docker exec "$ID" sh -c 'printf "Subject: x\r\n\r\nx\r\n" | timeout 20 busybox sendmail -v -f a@b.invalid -S 127.0.0.1 c@d.invalid' 2>&1) || true
grep -qF '452 4.3.1 Insufficient system storage' <<<"$said" || fail "a relay with 12 MB of room does not refuse a message: $said"
for _ in $(seq 1 30); do
  health=$(docker inspect -f '{{.State.Health.Status}} {{range .State.Health.Log}}{{.Output}}{{end}}' "$ID")
  [ "${health%% *}" != unhealthy ] || break
  sleep 1
done
case $health in
  unhealthy*'the disk of the mail queue in /var/spool/postfix has too little room, so Postfix refuses every message'*) ;;
  *) fail "Docker says of a relay that refuses every message: $health" ;;
esac
grep -qx 'smtp_relay_queue_has_room 0' <<<"$(docker exec "$ID" wget -qO- http://127.0.0.1:9154/metrics)" \
  || fail 'the metrics page does not say that the queue is full'
# The texts of the rule, one after the other, on one line of the log.
log=$(docker logs "$ID" 2>&1)
filters=$(sed -n '/alert: SmtpRelayQueueFull/,/for:/p' alerts/logql.yaml | grep -oE '\|= "[^"]+"' | sed 's/^|= "//; s/"$//')
[ "$(wc -l <<<"$filters")" -eq 2 ] || fail "SmtpRelayQueueFull reads other texts than this test knows: $filters"
while IFS= read -r filter; do
  log=$(grep -F -- "$filter" <<<"$log") || fail "the log has no line with SmtpRelayQueueFull's text '$filter'"
done <<<"$filters"
printf 'a full queue: refused, unhealthy, and in the log\n'

# A disk that turns read-only, as one with faults does. Postfix's open files refuse
# a remount, so an empty read-only folder over the queue stands in for it. The
# processes of Postfix that answer are there before it.
start_relay "$ID-v4" --cap-add SYS_ADMIN --security-opt apparmor=unconfined -e METRICS_PORT=9154
docker exec "$ID" healthcheck.sh || fail 'the healthcheck fails beside a relay with room'
grep -qx 'smtp_relay_queue_has_room 1' <<<"$(docker exec "$ID" wget -qO- http://127.0.0.1:9154/metrics)" \
  || fail 'the metrics page does not say that the queue has room'
docker exec "$ID" mount -t tmpfs -o ro none /var/spool/postfix || fail 'the test cannot make the queue read-only'
said=$(docker exec "$ID" healthcheck.sh) && fail 'the healthcheck passes with a queue that is read-only'
[ "$said" = 'the disk of the mail queue in /var/spool/postfix is read-only, so Postfix takes no message' ] \
  || fail "the healthcheck says of a queue that is read-only: $said"
grep -qx 'smtp_relay_queue_has_room 0' <<<"$(docker exec "$ID" wget -qO- http://127.0.0.1:9154/metrics)" \
  || fail 'the metrics page does not say that the queue is read-only'
printf 'a queue that is read-only: unhealthy, and on the metrics page\n'

printf 'smtp-relay image test: ok (Docker %s)\n' "$(docker version -f '{{.Server.Version}}')"

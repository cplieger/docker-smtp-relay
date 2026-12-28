#!/usr/bin/env bash
# Who can send mail over IPv6 through a published port, on this machine's Docker,
# and what a renewed certificate does.
# Usage: tests/image-test.sh [IMAGE] (default: docker-smtp-relay:smoke). While it
# runs, port 18025 is open on every IPv4 address of the machine.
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
  docker network rm "$ID-lan" "$ID-v4" "$ID-v6" >/dev/null 2>&1 || true
  rm -rf "${certs:-}"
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
docker network create --ipv6 "$ID-v6" >/dev/null
# A second IPv6 address of this machine, where the port must stay closed.
other6=$(docker network inspect -f '{{range .IPAM.Config}}{{println .Gateway}}{{end}}' "$ID-v6" | grep -F : | cut -d/ -f1) \
  || fail 'Docker gave the second network no IPv6 gateway, so there is no second address to test'
lan4=$(docker network inspect -f '{{range .IPAM.Config}}{{println .Gateway}}{{end}}' "$ID-lan" | grep -F .)

# The example's port on a network without IPv6, which is Docker's default, and
# the image's default ACCEPTED_NETWORKS, which holds that network's gateway.
port=$(sed -n 's/^      - "\(.*25:25\)"$/\1/p' compose.yaml)
[ -n "$port" ] || fail 'compose.yaml publishes no port 25'
grep -qxF "      - \"$port\"" README.md || fail "the README's copy of the example does not publish \"$port\""
start_relay "$ID-v4" -p "${port/%25:25/$PORT:25}"
expect accepted "${LAN6}a" "$lan4:$PORT" \
  'the example takes no mail over IPv4, so its silence over IPv6 proves nothing'
expect closed "${LAN6}a" "[${LAN6}1]:$PORT" \
  'the example answers over IPv6, where Docker shows the relay its own gateway instead of the caller'

# The setup in docs/hardening.md for devices with only IPv6: Docker passes each
# caller's own address on, so ACCEPTED_NETWORKS decides.
if grep -qF -- '- "[::]:25:25"' docs/hardening.md; then
  fail 'docs/hardening.md opens the port on every IPv6 address'
fi
start_relay "$ID-v6" -p "0.0.0.0:$PORT:25" -p "[${LAN6}1]:$PORT:25" -e "ACCEPTED_NETWORKS=${LAN6}a/128"
expect accepted "${LAN6}a" "[${LAN6}1]:$PORT" \
  'a device whose IPv6 address is in ACCEPTED_NETWORKS cannot send'
expect refused "${LAN6}b" "[${LAN6}1]:$PORT" \
  'the relay does not refuse a caller whose IPv6 address is not in ACCEPTED_NETWORKS'
expect closed "${LAN6}a" "[$other6]:$PORT" \
  'the port is open on an IPv6 address of the machine that nobody published'

# A renewed certificate, laid out as certbot does: live/ holds links into
# archive/, and a renewal turns them to the next file. Postfix reads the files in
# each new process for port 25. An idle one ends after 100 seconds, here after one.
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
docker exec "$ID" sh -c 'postconf -e max_idle=1s && postfix reload' >/dev/null 2>&1
sleep 2
first=$(serial <"$certs/archive/mail/fullchain1.pem")
[ -n "$first" ] && [ "$(offered)" = "$first" ] || fail 'the relay does not offer the mounted certificate'
# Neither may move, or the new certificate proves nothing.
lives() { docker inspect -f '{{.State.StartedAt}} {{.RestartCount}}' "$ID" && docker logs "$ID" 2>&1 | grep -c 'reload -- version'; }
before=$(lives)
make_cert 2
second=$(serial <"$certs/archive/mail/fullchain2.pem")
[ -n "$second" ] && [ "$second" != "$first" ] || fail 'the test made no second certificate'
got=$first
for _ in 1 2 3 4 5; do
  sleep 3 # longer than max_idle, or each look would keep the old process
  got=$(offered)
  [ "$got" = "$second" ] && break
done
[ "$got" = "$second" ] || fail 'the relay still offers the old certificate after a renewal'
[ "$(lives)" = "$before" ] || fail 'the relay was reloaded or restarted during the renewal'

# Only live/ is mounted: the links lead nowhere, and the start says so.
docker rm -f "$ID" >/dev/null
docker run -d --name "$ID" -e RELAY_HOST=relay.invalid -v "$certs/live:/etc/letsencrypt/live:ro" \
  -e SMTPD_TLS_CERT_FILE=/etc/letsencrypt/live/mail/fullchain.pem \
  -e SMTPD_TLS_KEY_FILE=/etc/letsencrypt/live/mail/privkey.pem "$IMAGE" >/dev/null
rc=$(timeout 30 docker wait "$ID") || rc='none within 30s'
[ "$rc" = 2 ] || fail "a certificate link that leads nowhere ends the start with $rc, want 2"
grep -q 'is a link whose target is not in the container' <<<"$(docker logs "$ID" 2>&1)" || fail 'the start does not explain the link'
printf 'a renewed certificate is offered without a restart, a dead link is explained\n'

printf 'smtp-relay image test: ok (Docker %s)\n' "$(docker version -f '{{.Server.Version}}')"

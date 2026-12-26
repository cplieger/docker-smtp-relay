#!/usr/bin/env bash
# Who can send mail over IPv6 through a published port, on this machine's Docker.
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
  docker network rm "$ID-lan" "$ID-v4" "$ID-v6" >/dev/null 2>&1 || true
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

# sends FROM TARGET -- the device with LAN address FROM hands TARGET a message.
# BusyBox's sendmail exits 0 for a refused recipient too, so its words decide.
sends() {
  local said
  said=$(docker run --rm --network "$ID-lan" --ip6 "$1" --entrypoint sh "$IMAGE" -c \
    'printf "Subject: probe\r\n\r\nprobe\r\n" | busybox timeout 20 busybox sendmail -f probe@example.invalid -S "$1" probe@example.invalid' \
    sh "$2" 2>&1) || said=${said:-no answer}
  printf 'from %s to %s: %s\n' "$1" "$2" "${said:-accepted}"
  [ -z "$said" ]
}

docker network create --ipv6 --subnet "$LAN6/64" \
  -o com.docker.network.bridge.gateway_mode_ipv4=routed \
  -o com.docker.network.bridge.gateway_mode_ipv6=routed "$ID-lan" >/dev/null
docker network create --ipv6=false "$ID-v4" >/dev/null
docker network create --ipv6 "$ID-v6" >/dev/null
lan4=$(docker network inspect -f '{{range .IPAM.Config}}{{println .Gateway}}{{end}}' "$ID-lan" | grep -F .)

# The example's port on a network without IPv6, which is Docker's default, and
# the image's default ACCEPTED_NETWORKS, which holds that network's gateway.
port=$(sed -n 's/^      - "\(.*25:25\)"$/\1/p' compose.yaml)
[ -n "$port" ] || fail 'compose.yaml publishes no port 25'
start_relay "$ID-v4" -p "${port/%25:25/$PORT:25}"
sends "${LAN6}a" "$lan4:$PORT" \
  || fail 'the example takes no mail over IPv4, so its silence over IPv6 proves nothing'
if sends "${LAN6}a" "[${LAN6}1]:$PORT"; then
  fail "anyone who reaches the example over IPv6 can send mail, because Docker shows the relay its own gateway there"
fi

# The setup in docs/hardening.md for devices with only IPv6: Docker passes each
# caller's own address on, so ACCEPTED_NETWORKS decides.
start_relay "$ID-v6" -p "0.0.0.0:$PORT:25" -p "[::]:$PORT:25" -e "ACCEPTED_NETWORKS=${LAN6}a/128"
sends "${LAN6}a" "[${LAN6}1]:$PORT" \
  || fail 'a device whose IPv6 address is in ACCEPTED_NETWORKS cannot send'
if sends "${LAN6}b" "[${LAN6}1]:$PORT"; then
  fail 'a caller whose IPv6 address is not in ACCEPTED_NETWORKS can send'
fi

printf 'smtp-relay image test: ok (Docker %s)\n' "$(docker version -f '{{.Server.Version}}')"

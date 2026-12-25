#!/bin/bash
# Builds the images and tests them as a throwaway Compose project, "wired-docker-test", which is removed again.
# The ports 12000 to 12002 of this computer are used, and only there: not those of compose.yaml.

set -euo pipefail

cd "$(dirname "$0")/.."

override=$(mktemp)
# The server shares the network of the tracker, as both share that of the host in compose.yaml.
cat > "$override" <<'END'
services:
  wired:
    network_mode: service:trackerd
  trackerd:
    network_mode: !reset null
    ports:
      - "127.0.0.1:12000:2000"
      - "127.0.0.1:12001:2001"
      - "127.0.0.1:12002:2002"
END

compose() {
	docker compose -p wired-docker-test -f compose.yaml -f "$override" "$@"
}

cleanup() {
	compose down --volumes --rmi local > /dev/null 2>&1 || true
	rm -f "$override"
}
trap cleanup EXIT

step() {
	echo "== $*"
}

fail() {
	echo "FAILED: $*" >&2
	compose logs --tail 50 >&2
	exit 1
}

client() {
	python3 -B docker/test_client.py "$1" "${password:-}" || fail "$1"
}

passwords() {
	compose logs --no-log-prefix wired | sed -n 's/^Created the account "admin" with the password: //p'
}

# Runs a command in the container with $dir set to the folder of the server process in /proc. Its name finds it
# also where another architecture is emulated, unlike pidof.
in_process() {
	wired sh -c 'dir=$(grep -lx wired /proc/[0-9]*/comm) && dir=${dir%/comm} && '"$1"
}

healthy() {
	for _ in $(seq 60); do
		[ "$(docker inspect -f '{{.State.Health.Status}}' "$(compose ps -q "$1")")" = healthy ] && return
		sleep 1
	done

	fail "$1 is not healthy"
}

wired() {
	compose exec -T wired "$@"
}

step "build"
compose build --quiet

step "interrupted first starts"
compose up -d trackerd
for delay in 0.05 0.2 0.4 0.6; do
	compose up -d wired 2> /dev/null
	sleep $delay
	compose kill wired 2> /dev/null
done

step "first start"
compose up -d
healthy wired
healthy trackerd
password=$(passwords | tail -n 1)
[ -n "$password" ] || fail "no password in the log"
wired grep -q '^admin:\$pbkdf2-sha256\$i=600000\$' users || fail "the password is not stored as a hash"

step "logins, guest rights, chat, transfers"
client first

step "registration with the tracker"
client tracker

step "user, read-only root"
in_process 'grep -q "^Uid:.1000.1000" $dir/status' || fail "wired does not run as user 1000"
in_process 'grep -q "^CapEff:.0000000000000000" $dir/status' || fail "wired has capabilities"
wired touch /usr/local/x 2> /dev/null && fail "the root file system is writable"

step "health check of a server that doesn't answer"
wired healthcheck etc/wired.conf || fail "a running server is unhealthy"
in_process 'kill -STOP ${dir#/proc/}'
wired healthcheck etc/wired.conf && fail "a stopped server is healthy"
in_process 'kill -CONT ${dir#/proc/}'

step "reload on HUP"
wired sed -i 's/^name = .*/name = Renamed Server/' etc/wired.conf
compose kill -s HUP wired
sleep 1
[ "$(client name)" = "Renamed Server" ] || fail "HUP did not reload the config"

step "stop"
start=$SECONDS
compose stop wired
[ $((SECONDS - start)) -le 5 ] || fail "stopping took $((SECONDS - start)) seconds"
code=$(docker inspect -f '{{.State.ExitCode}}' "$(compose ps -aq wired)")
[ "$code" = 0 ] || fail "exit code $code"

step "restart"
before=$(passwords)
compose start wired
healthy wired
client again

step "a new image with the old volume"
printf 'FROM wired-docker-test-wired\nLABEL updated=yes\n' | docker build --quiet -t wired-docker-test-wired - > /dev/null
compose up -d --no-build wired
healthy wired
client again
[ -z "$(passwords)" ] || fail "a new container printed a password"
[ "$(client name)" = "Renamed Server" ] || fail "the config was changed"

echo "All tests passed."

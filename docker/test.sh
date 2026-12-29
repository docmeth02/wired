#!/bin/bash
# Builds the images and tests them as a throwaway Compose project, "wired-docker-test", which is removed again.
# With a folder as argument, the tested images are saved there, with $VERSION as their version.
# The ports 12000 to 12002 of this computer are used, and only there: not those of compose.yaml.

set -euo pipefail

images=${1:-}
[ -z "$images" ] || { mkdir -p "$images" && images=$(cd "$images" && pwd); }
cd "$(dirname "$0")/.."

# Takes precedence over an .env file.
export LEGACY_TLS=

override=$(mktemp)
# The server shares the network of the tracker, as both share that of the host in compose.yaml. Without the names of the
# published images, only those built here can be used.
cat > "$override" <<'END'
services:
  wired:
    image: !reset null
    network_mode: service:trackerd
  trackerd:
    image: !reset null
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

# Creates the containers again with LEGACY_TLS set to $1.
start_with() {
	LEGACY_TLS=$1 compose up -d
	healthy wired
	healthy trackerd
}

config_hashes() {
	wired sh -c 'grep -vi "^legacy tls" etc/wired.conf | sha256sum; stat -c "%U %G %a" etc/wired.conf'
}

tracker_setting() {
	compose exec -T trackerd grep "^legacy tls" etc/trackerd.conf
}

step "build"
# Not with Compose, which would add labels with the name of this project to the images.
for service in wired trackerd; do
	docker build --quiet --target $service --build-arg VERSION="${VERSION:-}" -t wired-docker-test-$service . > /dev/null
done
if [ -n "$images" ]; then
	docker save -o "$images/wired.tar" wired-docker-test-wired
	docker save -o "$images/wired-trackerd.tar" wired-docker-test-trackerd
fi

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

step "groups and invitation codes of a new server"
[ "$(wired grep -c "^[^#]" groups)" = 2 ] || fail "not the groups of a new server"
client invitation

step "registration with the tracker"
client tracker

step "LEGACY_TLS"
client original_refused
wired chmod 640 etc/wired.conf
before=$(config_hashes)
start_with yes
client original
client again
[ "$(wired grep "^legacy tls" etc/wired.conf)" = "legacy tls = yes" ] || fail "wired.conf was not changed"
[ "$(tracker_setting)" = "legacy tls = yes" ] || fail "trackerd.conf was not changed"
[ "$(config_hashes)" = "$before" ] || fail "something else in the config was changed"
start_with ""
client original
start_with no
client original_refused
[ "$(config_hashes)" = "$before" ] || fail "something else in the config was changed"

# A config from before the setting existed, with a last line that has no end.
wired sh -c 'grep -v "^legacy tls" etc/wired.conf | sed "/^$/d" | head -c -1 > etc/new && mv etc/new etc/wired.conf'
before=$(wired sed '$a\' etc/wired.conf)
start_with ""
[ "$(wired sed '$a\' etc/wired.conf)" = "$before" ] || fail "the config was changed without LEGACY_TLS"
client original_refused
start_with yes
[ "$(wired cat etc/wired.conf)" = "$before"$'\n'"legacy tls = yes" ] || fail "the setting was not added"
client original

LEGACY_TLS=maybe compose up -d --no-deps wired
sleep 3
# Not with -q, which stops at the first of several lines, so that the command before it fails.
compose logs wired | grep 'LEGACY_TLS must be "yes", "no" or empty, but it is "maybe"' > /dev/null || fail "no error for a wrong value"
[ "$(docker inspect -f '{{.RestartCount}}' "$(compose ps -aq wired)")" != 0 ] || fail "the server runs with a wrong value"
start_with no
client original_refused

step "user, read-only root"
in_process 'grep -q "^Uid:.1000.1000" $dir/status' || fail "wired does not run as user 1000"
in_process 'grep -q "^CapEff:.0000000000000000" $dir/status' || fail "wired has capabilities"
wired touch /usr/local/x 2> /dev/null && fail "the root file system is writable"

step "health check of a server that doesn't answer"
wired healthcheck etc/wired.conf || fail "a running server is unhealthy"
in_process 'kill -STOP ${dir#/proc/}'
wired healthcheck etc/wired.conf && fail "a stopped server is healthy"
in_process 'kill -CONT ${dir#/proc/}'

step "health check of a server that only listens on a network interface"
wired sh -c 'echo "address = eth0" >> etc/wired.conf'
compose restart wired
healthy wired
wired sed -i '/^address = eth0/d' etc/wired.conf
compose restart wired
healthy wired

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

step "backup and restoring of the database"
wired wired backup-database copy > /dev/null || fail "no backup of a running server"
[ "$(wired stat -c "%U %a" copy)" = "wired 600" ] || fail "others can read the backup"
wired wired restore-database copy 2> /dev/null && fail "the database of a running server was replaced"
backup=$(mktemp)
compose cp wired:/data/copy "$backup" 2> /dev/null
wired rm copy
compose stop wired
compose run --rm --no-deps -T --entrypoint sh wired -c 'umask 077; cat > /data/copy' < "$backup"
rm "$backup"
compose run --rm --no-deps -T wired restore-database copy > /dev/null || fail "the database was not restored"
compose run --rm --no-deps -T wired restore-accounts | grep "No account has lost anything" > /dev/null || fail "restore-accounts"
compose start wired
healthy wired
wired rm copy database.old
client again

step "a new image with the old volume"
printf 'FROM wired-docker-test-wired\nLABEL updated=yes\n' | docker build --quiet -t wired-docker-test-wired - > /dev/null
compose up -d --no-build wired
healthy wired
client again
[ -z "$(passwords)" ] || fail "a new container printed a password"
[ "$(client name)" = "Renamed Server" ] || fail "the config was changed"

step "an existing server gets no groups and no registration"
wired sed -i '/^new accounts group = /d' etc/wired.conf
wired sed -i '/^[^#]/d' groups
files() {
	wired sha256sum etc/wired.conf groups users
}
before=$(files)
compose restart wired
healthy wired
client no_registration
[ "$(files)" = "$before" ] || fail "a file was changed"
wired rm groups etc/wired.conf
compose restart wired
healthy wired
client no_registration
wired grep "^[^#]" groups && fail "a missing file was created with groups"

step "invitation codes on an older server, as in docs/docker.md"
# The old line can be the last one.
wired sed -i '$!b; s/.*/#new accounts group = Users/' etc/wired.conf
wired sh -c 'printf "# no line break" >> groups'
wired sh -c 'grep -q "^Members:" groups || (echo; grep "^Members:" /usr/local/share/wired/groups) >> groups'
wired sed -i -e '$a new accounts group = Members' -e '/^#\?new accounts group *=/d' etc/wired.conf
compose kill -s HUP wired
sleep 1
client invitation

echo "All tests passed."

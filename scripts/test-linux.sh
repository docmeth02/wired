#!/bin/bash
# Builds and tests the current source folder in a Linux container. Each kind of build stays in a Docker volume of
# its own, so that only what has changed is compiled again.
#
# usage: scripts/test-linux.sh [-a arm64|amd64] [-n name] [-s] [-- ctest options]
#
#   -a    architecture, by default that of this machine; another one is emulated
#   -n    another name for the volumes, for a second source folder; both must not use the same ones
#   -s    build with AddressSanitizer and UndefinedBehaviorSanitizer

set -euo pipefail

source=$(cd "$(dirname "$0")/.." && pwd)
arch=$(uname -m | sed 's/aarch64/arm64/; s/x86_64/amd64/')
name=wired-linux-build
sanitize=OFF

while getopts a:n:s option; do
	case $option in
		a) arch=$OPTARG ;;
		n) name=$OPTARG ;;
		s) sanitize=ON ;;
		*) exit 2 ;;
	esac
done
shift $((OPTIND - 1))

image=wired-linux-tools:$arch
volume=$name-$arch
[ $sanitize = ON ] && volume+=-sanitize

docker build --quiet --platform "linux/$arch" --tag "$image" - < "$source/tests/linux/Dockerfile" > /dev/null

# A name with many addresses of both kinds.
hosts=()
for i in {1..20}; do
	hosts+=(--add-host "many-addresses.test:127.0.1.$i" --add-host "many-addresses.test:2001:db8:3::$i")
done

# Containers have no IPv6 loopback address by default, and some tests need a link-local one as well, or two networks.
docker run --rm --init --platform "linux/$arch" --network none --sysctl net.ipv6.conf.all.disable_ipv6=0 \
	--cap-add NET_ADMIN --tmpfs /tmp:exec --env LANG=C.UTF-8 --env SANITIZE=$sanitize "${hosts[@]}" \
	--volume "$source:/source:ro" --volume "$volume:/build" "$image" bash -euc '
		for address in fe80::1 fe80::2 2001:db8:1::1 2001:db8:1::2 2001:db8:2::1; do
			ip address add $address/64 dev lo nodad
		done
		exec setpriv --reuid=tester --regid=tester --init-groups env HOME=/home/tester USER=tester bash -euc "$0" - "$@"' '
			cmake -G Ninja -S /source -B /build -DWIRED_SANITIZE=$SANITIZE > /build/configure.log ||
				{ cat /build/configure.log; exit 1; }
			ninja -C /build --quiet
			ctest --test-dir /build --output-on-failure -j "$(nproc)" "$@"' "$@"

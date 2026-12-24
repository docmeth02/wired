#!/bin/bash
# Builds a static OpenSSL for the minimum macOS version of the products.
# Homebrew's library only supports the macOS version it was built on.
#
# usage: scripts/build-dependencies.sh <prefix>

set -euo pipefail

prefix=${1:?usage: $0 <prefix>}
mkdir -p "$prefix/share/licenses"
prefix=$(cd "$prefix" && pwd)

export MACOSX_DEPLOYMENT_TARGET=14.0
jobs=$(sysctl -n hw.ncpu)

openssl=openssl-3.5.10
openssl_sha256=809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

fetch() {	# url file sha256
	curl -fsSL --retry 3 -o "$2" "$1"
	echo "$3  $2" | shasum -a 256 -c - > /dev/null
}

build_openssl() {
	fetch "https://github.com/openssl/openssl/releases/download/$openssl/$openssl.tar.gz" openssl.tar.gz $openssl_sha256
	tar -xzf openssl.tar.gz
	cd $openssl
	# The library looks for modules below its prefix, so that must be a folder only the system can write to.
	./Configure darwin64-arm64-cc no-shared no-module no-tests no-docs no-apps \
		--prefix=/usr --libdir=lib --openssldir=/etc/ssl
	make -j"$jobs"
	make install_dev DESTDIR="$work/root"
	cp -R "$work/root/usr/" "$prefix"
	cp LICENSE.txt "$prefix/share/licenses/openssl.txt"
}

# In a list with || the function itself would go on after errors.
(build_openssl) > "$prefix/openssl.log" 2>&1 &
wait $! || { tail -30 "$prefix/openssl.log"; exit 1; }

ls -l "$prefix/lib"/*.a

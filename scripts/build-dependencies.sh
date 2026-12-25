#!/bin/bash
# Builds a static OpenSSL for Apple Silicon and Intel and for the minimum macOS version of the products.
# Homebrew's library only supports the machine and the macOS version it was built on.
#
# usage: scripts/build-dependencies.sh <prefix>

set -euo pipefail

prefix=${1:?usage: $0 <prefix>}
mkdir -p "$prefix/share/licenses"
prefix=$(cd "$prefix" && pwd)

MACOSX_DEPLOYMENT_TARGET=$(sed -n 's/^set(CMAKE_OSX_DEPLOYMENT_TARGET \([0-9.]*\) .*/\1/p' "$(dirname "$0")/../CMakeLists.txt")
export MACOSX_DEPLOYMENT_TARGET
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

build_openssl() {	# arch
	mkdir "$work/$1"
	cd "$work/$1"
	tar -xzf "$work/openssl.tar.gz" --strip-components 1
	# The library looks for modules below its prefix, so that must be a folder only the system can write to.
	./Configure "darwin64-$1-cc" no-shared no-module no-tests no-docs no-apps \
		--prefix=/usr --libdir=lib --openssldir=/etc/ssl
	make -j"$jobs"
	make install_dev DESTDIR="$work/$1/root"
}

build() {
	fetch "https://github.com/openssl/openssl/releases/download/$openssl/$openssl.tar.gz" openssl.tar.gz $openssl_sha256
	(build_openssl arm64)
	(build_openssl x86_64)

	# One copy of the headers has to fit both.
	diff -r "$work/arm64/root/usr/include" "$work/x86_64/root/usr/include"
	cp -R "$work/arm64/root/usr/" "$prefix"

	for library in libcrypto.a libssl.a; do
		lipo -create "$work/arm64/root/usr/lib/$library" "$work/x86_64/root/usr/lib/$library" -output "$prefix/lib/$library"
	done

	cp "$work/arm64/LICENSE.txt" "$prefix/share/licenses/openssl.txt"
}

# In a list with || the function itself would go on after errors.
(build) > "$prefix/openssl.log" 2>&1 &
wait $! || { tail -30 "$prefix/openssl.log"; exit 1; }

lipo -info "$prefix/lib"/*.a

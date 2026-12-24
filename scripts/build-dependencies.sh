#!/bin/bash
# Builds static OpenSSL and readline for the minimum macOS version of the products.
# Homebrew's libraries only support the macOS version they were built on.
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
readline=readline-8.3
readline_sha256=fe5383204467828cd495ee8d1d3c037a7eba1389c22bc6a041f627976f9061cc
readline_patches=(
	21f0a03106dbe697337cd25c70eb0edbaa2bdb6d595b45f83285cdd35bac84de
	e27364396ba9f6debf7cbaaf1a669e2b2854241ae07f7eca74ca8a8ba0c97472
	72dee13601ce38f6746eb15239999a7c56f8e1ff5eb1ec8153a1f213e4acdb29
	1f189c4566aa35950964647b9ec3be1a821e42b86048129c63eb7f9d4d2f5a74
	5481adbe161c9f6ba972c74db9e18c7aa351d3df3035cc4a673a1aa06247d1c6
	4ebd261a608287796e171af0ea9af5a1e3122e46672accda2484b6698c47c1a4)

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

build_readline() {
	local number=0 name checksum

	fetch "https://ftp.gnu.org/gnu/readline/$readline.tar.gz" readline.tar.gz $readline_sha256
	tar -xzf readline.tar.gz
	cd $readline

	for checksum in "${readline_patches[@]}"; do
		number=$((number + 1))
		name=$(printf 'readline83-%03d' $number)
		fetch "https://ftp.gnu.org/gnu/readline/$readline-patches/$name" "$name" "$checksum"
		patch -s -p0 < "$name"
	done

	./configure --disable-shared --enable-static --prefix="$prefix"
	make -j"$jobs"
	make install-headers install-static
	cp COPYING "$prefix/share/licenses/readline.txt"
}

(build_openssl) > "$prefix/openssl.log" 2>&1 &
openssl_pid=$!
(build_readline) > "$prefix/readline.log" 2>&1 &
readline_pid=$!

wait $openssl_pid || { tail -30 "$prefix/openssl.log"; exit 1; }
wait $readline_pid || { tail -30 "$prefix/readline.log"; exit 1; }

ls -l "$prefix/lib"/*.a

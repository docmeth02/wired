#!/bin/bash
# Builds, tests and packs a release: one zip file per app, one with the command line programs.
# The products are signed ad hoc and not notarized.
#
# usage: scripts/package.sh <version> <dependencies> <build folder> <output folder>
#
# <dependencies> is the prefix given to scripts/build-dependencies.sh.

set -euo pipefail

version=${1:?usage: $0 <version> <dependencies> <build folder> <output folder>}
dependencies=$(cd "${2:?}" && pwd)
build=${3:?}
output=${4:?}
source=$(cd "$(dirname "$0")/.." && pwd)

mkdir -p "$output"
output=$(cd "$output" && pwd)

# The default users would otherwise be the one who runs this script.
cmake -G Ninja -S "$source" -B "$build" -DCMAKE_BUILD_TYPE=Release \
	-DCMAKE_PREFIX_PATH="$dependencies" -DWD_USER=nobody -DWT_USER=nobody

programs=$(sed -n 's/^CMAKE_PROJECT_VERSION:STATIC=//p' "$build/CMakeCache.txt")
if [ "${version%%-*}" != "$programs" ]; then
	echo "The version of the programs in CMakeLists.txt is $programs, not ${version%%-*}." >&2
	exit 1
fi

cmake --build "$build"
ctest --test-dir "$build" --output-on-failure

build=$(cd "$build" && pwd)
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT

licenses() {	# folder program...
	local folder=$1 program
	shift
	mkdir -p "$folder/Licenses"

	for program in "$@"; do
		cp "$source/$program/LICENSE" "$folder/Licenses/$program.txt"
	done

	cp "$dependencies/share/licenses/openssl.txt" "$folder/Licenses/"
}

app() {	# name path
	local folder="$stage/$1-$version"

	mkdir -p "$folder"
	ditto "$2" "$folder/$(basename "$2")"
	codesign --verify --deep --strict "$folder/$(basename "$2")"
	licenses "$folder" libwired wired
}

app Wired-Classic "$build/WiredClient/Wired Classic.app"
app Wired-Server "$build/WiredServer/Wired Server.app"

tools="$stage/wired-tools-$version"
mkdir -p "$tools/etc" "$tools/man"
cp "$build/wired/wired" "$build/wired/wiredctl" "$build/trackerd/trackerd" "$build/trackerd/trackerdctl" "$build/wire/wire" "$tools/"
cp "$build/wired/etc/wired.conf" "$build/trackerd/etc/trackerd.conf" "$tools/etc/"
cp "$source"/{wired,trackerd,wire}/man/*.[1-8] "$tools/man/"
cp -R "$source/wired/run/" "$tools/"
cp "$source/trackerd/run/categories" "$tools/"
cp "$source/scripts/README-tools.txt" "$tools/README.txt"
licenses "$tools" libwired wired trackerd wire

# Nothing may depend on Homebrew, on a newer macOS or name the machine it was built on.
failed=0
while IFS= read -r -d '' file; do
	file -b "$file" | grep -q '^Mach-O' || continue

	if otool -L "$file" | tail -n +2 | grep -vE '^\s+(/usr/lib|/System/Library|@rpath)/|:$'; then
		echo "$file: unexpected library" >&2; failed=1
	fi

	if [ "$(vtool -show-build "$file" | awk '/minos/ { print $2 }' | sort -u)" != "14.0" ]; then
		echo "$file: wrong minimum macOS version" >&2; failed=1
	fi

	if strings - "$file" | grep -F -e "$source" -e "$HOME" -e "$dependencies" -e "$build"; then
		echo "$file: contains a local path" >&2; failed=1
	fi
done < <(find "$stage" -type f -print0)
[ $failed = 0 ]

for folder in "$stage"/*; do
	ditto -c -k --norsrc --keepParent "$folder" "$output/$(basename "$folder").zip"
done

cd "$output"
shasum -a 256 *-"$version".zip | tee "SHA256SUMS-$version.txt"

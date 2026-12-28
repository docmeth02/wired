#!/bin/bash
# Builds, tests and packs a release for Apple Silicon and Intel: one zip file per app, one with the command line programs.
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

# The default users would otherwise be the one who runs this script. An older build folder may have another minimum version.
options=(-G Ninja -S "$source" -DCMAKE_BUILD_TYPE=Release -DCMAKE_PREFIX_PATH="$dependencies"
	-DWD_USER=nobody -DWT_USER=nobody -UCMAKE_OSX_DEPLOYMENT_TARGET)

cmake "${options[@]}" -B "$build" -DCMAKE_OSX_ARCHITECTURES="arm64;x86_64" -DWIRED_MAC=OFF

# CMake builds Swift only for one architecture at a time.
swift_apps() {	# architecture
	cmake "${options[@]}" -B "$build/$1" -DCMAKE_OSX_ARCHITECTURES="$1"
	cmake --build "$build/$1" --target WiredMacBundle wired-mac-tests WiredServerBundle wired-server-app-tests wired trackerd wire
}

swift_apps arm64
swift_apps x86_64

cached() {	# variable
	sed -n "s/^$1:[A-Z]*=//p" "$build/CMakeCache.txt"
}

programs=$(cached CMAKE_PROJECT_VERSION)
if [ "${version%%-*}" != "$programs" ]; then
	echo "The version of the programs in CMakeLists.txt is $programs, not ${version%%-*}." >&2
	exit 1
fi

cmake --build "$build"
ctest --test-dir "$build" --output-on-failure

swift_tests='^wired-(mac|server-app)-'

if arch -arm64 /usr/bin/true 2> /dev/null; then
	ctest --test-dir "$build/arm64" --output-on-failure -R "$swift_tests"
else
	echo "This is an Intel Mac: the apps for Apple Silicon are not tested." >&2
fi

# arch also applies to what ctest starts. Homebrew's ctest and Python have no code for Intel and keep running as they are;
# the Python of Xcode has, and crashes with Rosetta.
if arch -x86_64 /usr/bin/true 2> /dev/null; then
	arch -x86_64 env ctest --test-dir "$build" --output-on-failure
	# The image tests read text in the images, which macOS can't do for Intel programs with Rosetta.
	ctest --test-dir "$build/x86_64" --output-on-failure -R "$swift_tests" -E 'ImageTests'
else
	echo "Rosetta is not installed: the programs for Intel are not tested." >&2
fi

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

identity=$(cached WIRED_SIGN_IDENTITY)

# Joins the two builds of an app, which only differ in their programs, and signs it from the inside out.
joined_app() {	# name folder bundle
	local joined="$stage/joined/$3" file path

	mkdir -p "$stage/joined"
	ditto "$build/arm64/$2/$3" "$joined"

	while IFS= read -r -d '' file; do
		file -b "$file" | grep -q '^Mach-O' || continue
		lipo -create "$file" "$build/x86_64/$2/$3/${file#"$joined/"}" -output "$file"
	done < <(find "$joined" -type f -print0)

	# The server inside Wired Classic Server.
	if [ -f "$joined/Contents/MacOS/wired" ]; then
		codesign --force --sign "$identity" --identifier com.zanka.WiredServer.wired "$joined/Contents/MacOS/wired"
	fi

	for path in "$joined"/Contents/Frameworks/*.framework "$joined"; do
		codesign --force --sign "$identity" "$path"
	done

	app "$1" "$joined"
	find "$source/$2" -maxdepth 1 -name '*-LICENSE.txt' -exec cp {} "$stage/$1-$version/Licenses/" \;
	rm -r "$stage/joined"
}

joined_app Wired-Classic WiredMac "Wired Classic.app"
joined_app Wired-Classic-Server WiredServer "Wired Classic Server.app"

tools="$stage/wired-tools-$version"
mkdir -p "$tools/etc" "$tools/man"
cp "$build/wired/wired" "$build/wired/wiredctl" "$build/trackerd/trackerd" "$build/trackerd/trackerdctl" "$build/wire/wire" "$tools/"
cp "$build/wired/etc/wired.conf" "$build/trackerd/etc/trackerd.conf" "$tools/etc/"
cp "$source"/{wired,trackerd,wire}/man/*.[1-8] "$tools/man/"
cp -R "$source/wired/run/" "$tools/"
cp "$source/trackerd/run/categories" "$tools/"
cp "$source/scripts/README-tools.txt" "$tools/README.txt"
licenses "$tools" libwired wired trackerd wire

# Every program has to run on both architectures and the oldest macOS, and must not need Homebrew or name the
# machine it was built on.
minimum=$(cached CMAKE_OSX_DEPLOYMENT_TARGET)
app_minimum() {	# path
	plutil -extract LSMinimumSystemVersion raw "$stage/$1/Contents/Info.plist"
}

client_minimum=$(app_minimum "Wired-Classic-$version/Wired Classic.app")
server_minimum=$(app_minimum "Wired-Classic-Server-$version/Wired Classic Server.app")
failed=0
while IFS= read -r -d '' file; do
	file -b "$file" | grep -q '^Mach-O' || continue

	if [ "$(lipo -archs "$file" | tr ' ' '\n' | sort | xargs)" != "arm64 x86_64" ]; then
		echo "$file: wrong architectures" >&2; failed=1
	fi

	if otool -L "$file" | tail -n +2 | grep -vE '^\s+(/usr/lib|/System/Library|@rpath)/|:$'; then
		echo "$file: unexpected library" >&2; failed=1
	fi

	case "$file" in
		*"/Wired Classic") expected=$client_minimum ;;
		*"/Wired Classic Server") expected=$server_minimum ;;
		*) expected=$minimum ;;
	esac

	if [ "$(vtool -show-build "$file" | awk '/minos/ { print $2 }' | sort -u)" != "$expected" ]; then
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

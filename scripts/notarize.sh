#!/bin/bash
# Signs the zip files of a release for macOS with a Developer ID, has Apple notarize them and packs them again.
# Nothing is built: it works with the files that GitHub has built and tested.
#
# usage: scripts/notarize.sh <version> <identity> <profile> <input folder> <output folder>
#
# <identity> is the certificate, such as "Developer ID Application" if there is only one, or its SHA-1 hash.
# <profile> is the login that "xcrun notarytool store-credentials <profile>" has saved in the keychain.
# With "-" as the profile it only signs, to try the programs before they are sent to Apple.
# <input folder> holds the zip files and SHA256SUMS-<version>.txt.

set -euo pipefail

usage="usage: $0 <version> <identity> <profile> <input folder> <output folder>"
version=${1:?$usage}
identity=${2:?$usage}
profile=${3:?$usage}
input=$(cd "${4:?$usage}" && pwd)
mkdir -p "${5:?$usage}"
output=$(cd "$5" && pwd)

if [ "$input" = "$output" ]; then
	echo "The output folder must not be the input folder." >&2
	exit 1
fi

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/files"

(cd "$input" && shasum -a 256 -c "SHA256SUMS-$version.txt")

for name in Wired-Classic Wired-Server wired-tools; do
	ditto -x -k "$input/$name-$version.zip" "$stage/files"
done

tools="$stage/files/wired-tools-$version"
apps=("$stage/files/Wired-Classic-$version/Wired Classic.app" "$stage/files/Wired-Server-$version/Wired Server.app")

sign() {	# path...
	codesign --force --sign "$identity" --options runtime --timestamp --preserve-metadata=identifier "$@"
}

# From the inside out: the signature of an app covers those of the code in it.
for app in "${apps[@]}"; do
	main=$(plutil -extract CFBundleExecutable raw "$app/Contents/Info.plist")

	for file in "$app"/Contents/Frameworks/*.framework "$app"/Contents/MacOS/*; do
		[ "$file" = "$app/Contents/MacOS/$main" ] || sign "$file"
	done

	sign "$app"
	codesign --verify --deep --strict "$app"
done

sign "$tools/wire" "$tools/wired" "$tools/trackerd"
codesign --verify --strict "$tools/wire" "$tools/wired" "$tools/trackerd"

if [ "$profile" = - ]; then
	echo "Signed only, not notarized."
else
	ditto -c -k --keepParent "$stage/files" "$stage/submission.zip"
	xcrun notarytool submit "$stage/submission.zip" --keychain-profile "$profile" --wait \
		--output-format plist > "$stage/result.plist" || true

	if ! id=$(plutil -extract id raw "$stage/result.plist" 2> /dev/null); then
		echo "Nothing was sent to Apple." >&2
		exit 1
	fi

	status=$(plutil -extract status raw "$stage/result.plist" 2> /dev/null) || status=unknown
	echo "Notarization $id: $status"

	if [ "$status" != Accepted ]; then
		xcrun notarytool log "$id" --keychain-profile "$profile" >&2
		exit 1
	fi

	# Lets the apps start without a connection to Apple. Programs outside of an app can't hold a ticket.
	for app in "${apps[@]}"; do
		xcrun stapler staple "$app"
		spctl --assess --type execute --verbose=2 "$app"
	done

	perl -0pi -e 's/The programs are not notarized\..*?<this folder>\n/The programs are notarized. macOS asks Apple about them at the first start, so\nthat needs a connection to the internet.\n/s
		or die "README.txt has changed\n"' "$tools/README.txt"
fi

for folder in "$stage"/files/*; do
	ditto -c -k --norsrc --keepParent "$folder" "$output/$(basename "$folder").zip"
done

cd "$output"
shasum -a 256 *-"$version".zip | tee "SHA256SUMS-$version.txt"

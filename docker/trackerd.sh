#!/bin/bash
# Creates whatever is missing in /data and starts the tracker. Nothing that exists is ever changed, except
# "legacy tls" in the config if LEGACY_TLS is set.
set -euo pipefail

share=/usr/local/share/trackerd

# A file gets its name only once it is complete, so that an interrupted start leaves no half of one.
create() {
	cat > "$1.new"
	sync "$1.new"
	mv "$1.new" "$1"
}

mkdir -p etc

if [ ! -e etc/trackerd.conf ]; then
	sed -e 's/^pid = .*/pid =/' \
		-e 's/^status = .*/status =/' \
		"$share/trackerd.conf" | create etc/trackerd.conf
fi

set-legacy-tls etc/trackerd.conf

for file in banlist categories; do
	[ -e $file ] || create $file < "$share/$file"
done

exec trackerd -D -d /data 2>&1

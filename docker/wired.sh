#!/bin/bash
# Creates whatever is missing in /data and starts the server. Nothing that exists is ever changed, except
# "legacy tls" in the config if LEGACY_TLS is set. With arguments, wired runs with these instead of the server.
set -euo pipefail

[ $# = 0 ] || exec wired "$@"

share=/usr/local/share/wired

# A file gets its name only once it is complete, so that an interrupted start leaves no half of one.
create() {
	cat > "$1.new"
	sync "$1.new"
	mv "$1.new" "$1"
}

mkdir -p etc files

# Only a new server has groups, and lets users register with an invitation code. If a file is missing in an existing one,
# it is created without them.
if [ ! -e etc/wired.conf ]; then
	[ -e users ] && registration='s/^new accounts group = /#&/' || registration=

	# The server registers with the tracker next to it at the address of this computer, which is then listed. That is
	# an IPv6 address only if there is no other, because more people can reach IPv4.
	addresses=$(hostname -I | tr ' ' '\n')
	address=$(grep -m 1 -F . <<< "$addresses" || grep -m 1 : <<< "$addresses" | sed 's/.*/[&]/' || echo 127.0.0.1)

	sed -e "$registration" \
		-e 's/^register = .*/register = yes/' \
		-e "s|^#tracker = .*|tracker = wiredtracker://$address/|" \
		-e 's/^#index time = .*/index time = 3600/' \
		-e 's/^pid = .*/pid =/' \
		-e 's/^status = .*/status =/' \
		"$share/wired.conf" | create etc/wired.conf
fi

set-legacy-tls etc/wired.conf

for file in banlist news; do
	[ -e $file ] || create $file < "$share/$file"
done

if [ ! -e groups ]; then
	[ ! -e users ] && grep -q '^new accounts group = Members$' etc/wired.conf && groups= || groups='^#'
	grep "$groups" "$share/groups" | create groups
fi

# The accounts come last: once they exist, the first start is complete.
if [ ! -e users ]; then
	for folder in "$share"/files/*; do
		target="files/${folder##*/}"

		if [ ! -e "$target" ]; then
			rm -rf "$target.new"
			cp -R "$folder" "$target.new"
			mv "$target.new" "$target"
		fi
	done

	# Clients send the SHA-1 of a password. The server stores a salted PBKDF2 hash of that, see wired/passwords.c.
	password=$(openssl rand -hex 12)
	token=$(printf %s "$password" | sha1sum | cut -d ' ' -f 1)
	salt=$(openssl rand -hex 16)
	hash=$(openssl kdf -binary -keylen 32 -kdfopt digest:SHA256 -kdfopt "pass:$token" \
		-kdfopt "hexsalt:$salt" -kdfopt iter:600000 PBKDF2 | base64)
	salt=$(printf '%b' "$(sed 's/../\\x&/g' <<< "$salt")" | base64)
	[ ${#salt} = 24 ] && [ ${#hash} = 44 ] || { echo "Could not hash the admin password" >&2; exit 1; }

	# Guests may only download: the rights are listed at the top of the file, "download" is the fifth.
	sed -e "s|^admin::|admin:\$pbkdf2-sha256\$i=600000\$$salt\$$hash:|" \
		-e 's/^guest:.*/guest:::0:0:0:0:1:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0:0/' \
		"$share/users" > users.new
	grep -q '^admin:\$pbkdf2-sha256\$' users.new
	sync users.new

	# Printed before the file counts, so that an interrupted start can't lose the password.
	echo "Created the account \"admin\" with the password: $password"
	mv users.new users
fi

# After a reboot the tracker may not be listening yet, and the server would only try again after an hour.
if grep -qi '^register *= *yes' etc/wired.conf; then
	( (sleep 30 && kill -USR1 $$) & )
fi

exec wired -D -d /data 2>&1

#!/bin/bash
# Sets "legacy tls" in the given config to LEGACY_TLS, and leaves everything else as it is. If the variable is empty,
# the config decides.
set -euo pipefail

case "${LEGACY_TLS:-}" in
	"") exit ;;
	yes | no) ;;
	*)
		echo "LEGACY_TLS must be \"yes\", \"no\" or empty, but it is \"$LEGACY_TLS\"" >&2
		exit 1
		;;
esac

config=$(readlink -f "$1")
line="legacy tls = $LEGACY_TLS"
pattern='^[[:space:]]*legacy tls[[:space:]]*=.*'

# The file gets its name only once it is complete.
trap 'rm -f "$config.new"' EXIT

if grep -qi "$pattern" "$config"; then
	sed "s/$pattern/$line/I" "$config" > "$config.new"
else
	# the first command ends the last line if it has no end
	{ sed '$a\' "$config"; echo "$line"; } > "$config.new"
fi

if ! cmp -s "$config" "$config.new"; then
	chown --reference="$config" "$config.new"
	chmod --reference="$config" "$config.new"
	sync "$config.new"
	mv -f "$config.new" "$config"
fi

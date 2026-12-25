#!/bin/sh
# Succeeds if the server or tracker whose config is given answers a greeting on this computer.
port=$(sed -n 's/^port *= *\([0-9]*\).*/\1/p' "$1")
addresses=$(sed -n 's/^address *= *//p' "$1")

# It may only listen on some addresses, or on those of one kind.
for address in $addresses 127.0.0.1 ::1; do
	case $address in
		*:*) address="[$address]" ;;
	esac

	{ printf 'HELLO\4'; sleep 2; } |
		timeout 5 openssl s_client -quiet -no_ign_eof -connect "$address:$port" 2> /dev/null |
		grep -aq '^200 ' && exit
done

exit 1

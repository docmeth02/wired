#!/bin/bash
# Succeeds if the server or tracker whose config is given answers a greeting on this computer.
port=$(sed -n 's/^port *= *\([0-9]*\).*/\1/p' "$1")
addresses=$(sed -n 's/^address *= *//p' "$1")

# It may only listen on some addresses, on those of one kind or on those of a network interface.
for address in $addresses 127.0.0.1 ::1 $(hostname -I); do
	case $address in
		*:*) address="[$address]" ;;
	esac

	timeout 5 openssl s_client -quiet -no_ign_eof -connect "$address:$port" 2> /dev/null < <(printf 'HELLO\4'; sleep 2) |
		grep -aq '^200 ' && exit
done

exit 1

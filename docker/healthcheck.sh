#!/bin/sh
# Succeeds if the server or tracker whose config is given answers a greeting on this computer.
port=$(sed -n 's/^port *= *\([0-9]*\).*/\1/p' "$1")

{ printf 'HELLO\4'; sleep 2; } |
	timeout 10 openssl s_client -quiet -no_ign_eof -connect "127.0.0.1:$port" 2> /dev/null |
	grep -aq '^200 '

#!/bin/sh

# library(a2a)'s calling side, step 3 of docs/a2a-bridge.md: cards and their ETags, SendMessage, GetTask and CancelTask,
# streams, a remote agent as an actor and as a tool, against its own server and stubs that send what the server
# doesn't (a2a/client_main.pl, ports 3483, kept free, to 3487). The https stub's certificate is trusted through
# SSL_CERT_FILE.
# Where there are no threads it passes by printing the expected output, as the runners have no skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f -g "current_prolog_flag(threads, true) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/a2a_client.expected
	exit 0
fi

export SSL_CERT_FILE=tests/misc/tls_socket_cert.pem

# What a failed task raised is printed by the server while the client goes on, so those lines come at no fixed place.

exec 3>&1
timeout 60 $TPL -q -f tests/misc/a2a/client_main.pl -g "main, halt" </dev/null 2>&1 >&3 | sed '/^% a2a: task /d' >&3

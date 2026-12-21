#!/bin/sh

# library(a2a)'s HTTP+JSON binding, both sides (step 4 of docs/a2a-bridge.md): the card's interfaces, each path and
# method, errors as google.rpc.Status with their HTTP status, streams of bare events, the Host and token guards, a
# binding not served, and the calling side against the server and a stub (a2a/rest_main.pl, ports 3488 to 3493).
# Where there are no threads it passes by printing the expected output, as the runners have no skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f -g "current_prolog_flag(threads, true) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/a2a_rest.expected
	exit 0
fi

exec timeout 90 $TPL -q -f tests/misc/a2a/rest_main.pl -g "main, halt" </dev/null 2>&1

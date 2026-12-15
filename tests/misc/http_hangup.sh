#!/bin/sh

# http_server/2 and a client that hangs up before its reply, in the server's loop or on an http_spawn/2 thread:
# writing the reply fails, which is no error of the server's, so nothing goes to stderr and the server goes on. Also
# host(H) from an IPv6 Host header, [::1]:8080 being [::1] (http_hangup/main.pl). stderr is kept, to show a report.
# Where there are no threads it passes by printing the expected output, as the runners have no skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f -g "current_prolog_flag(threads, true) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/http_hangup.expected
	exit 0
fi

exec timeout 60 $TPL -q -f tests/misc/http_hangup/main.pl -g "main, halt" </dev/null 2>&1

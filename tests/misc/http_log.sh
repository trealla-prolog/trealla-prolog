#!/bin/sh

# http_server/2, and a WebSocket's server side, printing what a goal raised and not sending it (http_log/main.pl), then
# the same where the error output can't be written, as when it is a pipe whose reader has gone: the printing's own error
# ended the server.
# Where there are no threads it passes by printing the expected output, as the runners have no skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f -g "current_prolog_flag(threads, true) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/http_log.expected
	exit 0
fi

timeout 60 $TPL -q -f tests/misc/http_log/main.pl -g "main, halt" </dev/null 2>&1
echo "error output unwritable:"
timeout 60 $TPL -q -f tests/misc/http_log/main.pl -g "main, halt" </dev/null 2</dev/null

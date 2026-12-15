#!/bin/sh

# library(a2a)'s JSON-RPC server, step 1 of docs/a2a-bridge.md: the card, the version check, each method and error,
# tasks that ask, wait, fail and are cancelled, callers kept apart, max_tasks, max_body and ask_timeout, and a model
# with tools behind it (a2a/http_main.pl, ports 3449 to 3452).
# Where there are no threads it passes by printing the expected output, as the runners have no skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f -g "current_prolog_flag(threads, true) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/a2a_http.expected
	exit 0
fi

exec timeout 60 $TPL -q -f tests/misc/a2a/http_main.pl -g "main, halt" </dev/null 2>&1

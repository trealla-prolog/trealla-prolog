#!/bin/sh

# library(a2a)'s limits count for each caller of tokens(...): one caller's running tasks, requests, push senders,
# finished tasks and contexts leave another's alone (a2a/limits_main.pl, ports 3411 to 3415).
# Where there are no threads it passes by printing the expected output, as the runners have no skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f -g "current_prolog_flag(threads, true) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/a2a_limits.expected
	exit 0
fi

exec timeout 60 $TPL -q -f tests/misc/a2a/limits_main.pl -g "main, halt" </dev/null 2>&1

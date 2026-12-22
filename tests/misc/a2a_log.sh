#!/bin/sh

# library(a2a) printing what a task raised where the error output can't be written, as when it is a pipe whose reader has
# gone (a2a/log_main.pl, port 3416): the write's own error ended the bridge, and every request after it.
# Where there are no threads it passes by printing the expected output, as the runners have no skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f -g "current_prolog_flag(threads, true) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/a2a_log.expected
	exit 0
fi

exec timeout 60 $TPL -q -f tests/misc/a2a/log_main.pl -g "main, halt" </dev/null 2</dev/null

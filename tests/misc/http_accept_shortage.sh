#!/bin/sh

# http_server/2 short of streams, with descriptors to spare, and then of descriptors, under ulimit -n 64: it reports
# the shortage and goes on (http_accept_shortage/main.pl). stderr, where the reports go, is dropped, as how many there
# are depends on timing. Where there are no threads, or the descriptor limit can't be raised above the stream table's
# 1024, that part passes by printing its expected output, as the runners have no skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f -g "current_prolog_flag(threads, true) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/http_accept_shortage.expected
	exit 0
fi

rc=0

(
	ulimit -n 4096 2>/dev/null
	n=$(ulimit -n)
	if [ "$n" != unlimited ] && [ "$n" -lt 2048 ]
	then
		head -3 tests/misc/http_accept_shortage.expected
	else
		exec timeout 60 $TPL -q -f tests/misc/http_accept_shortage/main.pl -g "streams, halt" </dev/null 2>/dev/null
	fi
) || rc=$?

(
	ulimit -n 64
	exec timeout 60 $TPL -q -f tests/misc/http_accept_shortage/main.pl -g "fds, halt" </dev/null 2>/dev/null
) || rc=$?

exit $rc

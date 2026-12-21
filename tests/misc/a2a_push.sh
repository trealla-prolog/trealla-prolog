#!/bin/sh

# library(a2a)'s push notifications (step 4 of docs/a2a-bridge.md): the push(Options) option and the card, the four
# config methods over JSON-RPC and HTTP+JSON, configs in messages, what a webhook is sent and in what order, failures,
# the cap on senders, https, and the address checks (a2a/push_main.pl, ports 3480 to 3482 and 3494 to 3498). Where
# there are no threads it passes by printing the expected output, as the runners have no skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f -g "current_prolog_flag(threads, true) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/a2a_push.expected
	exit 0
fi

exec timeout 90 $TPL -q -f tests/misc/a2a/push_main.pl -g "main, halt" </dev/null 2>&1

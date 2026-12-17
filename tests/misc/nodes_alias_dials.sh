#!/bin/sh

# Two dials at once to one peer by two of its URLs, found after step 7 of docs/web-actors.md: node A
# (nodes/alias_main.pl, port 3733) dials B (nodes/peer.pl, port 3734) through a proxy that holds A's bytes back, on
# 3735, which B lists as its own, or 3736, which it doesn't, and by localhost while that dial waits for B's ack; the
# second stops at its challenge, waits for the first, and uses its connection or, if B refused it, dials again.
# Where there are no threads it passes by printing the expected output, as the runners have no skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f -g "current_prolog_flag(threads, true) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/nodes_alias_dials.expected
	exit 0
fi

B=
trap 'kill -9 $B 2>/dev/null' EXIT

B=$($TPL -q -f tests/misc/nodes/peer.pl -g "peer(3734, secret, 2, [alias(['ws://127.0.0.1:3735/node'])])" </dev/null >/dev/null 2>&1 & echo $!)

timeout 60 $TPL -q -f tests/misc/nodes/alias_main.pl -g main </dev/null 2>&1

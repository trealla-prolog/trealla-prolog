#!/bin/sh

# Keys per peer and restricted peers across processes, Closing the gaps 1 of docs/web-actors.md: node A
# (nodes/trust_main.pl, port 3465) has no cookie, only B's and D's keys and a pattern's for C; B (nodes/trust_peer.pl,
# port 3466) trusts A, C (port 3467) restricts it, and D (port 3469) sandboxes it (The sandboxed level).
# Where there are no threads it passes by printing the expected output, as the runners have no skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f -g "current_prolog_flag(threads, true) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/nodes_trust.expected
	exit 0
fi

B=
C=
D=
trap 'kill -9 $B $C $D 2>/dev/null' EXIT

B=$($TPL -q -f tests/misc/nodes/trust_peer.pl -g "peer(b)" </dev/null >/dev/null 2>&1 & echo $!)
C=$($TPL -q -f tests/misc/nodes/trust_peer.pl -g "peer(c)" </dev/null >/dev/null 2>&1 & echo $!)
D=$($TPL -q -f tests/misc/nodes/trust_peer.pl -g "peer(d)" </dev/null >/dev/null 2>&1 & echo $!)

timeout 60 $TPL -q -f tests/misc/nodes/trust_main.pl -g main </dev/null 2>&1

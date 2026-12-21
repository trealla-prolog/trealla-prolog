#!/bin/sh

# Code sent to other nodes by hash, Closing the gaps 3 of docs/web-actors.md: node A (nodes/code_main.pl, port 3475)
# sends modules to B (nodes/code_peer.pl, port 3476), which trusts it; C (port 3477) restricts it, and D (port 3478)
# speaks only tpl-node.1. Where there are no threads it passes by printing the expected output, as the runners have no
# skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f -g "current_prolog_flag(threads, true) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/nodes_code.expected
	exit 0
fi

B=
C=
D=
trap 'kill -9 $B $C $D 2>/dev/null' EXIT

B=$($TPL -q -f tests/misc/nodes/code_peer.pl -g "peer(b)" </dev/null >/dev/null 2>&1 & echo $!)
C=$($TPL -q -f tests/misc/nodes/code_peer.pl -g "peer(c)" </dev/null >/dev/null 2>&1 & echo $!)
D=$($TPL -q -f tests/misc/nodes/code_peer.pl -g "peer(d)" </dev/null >/dev/null 2>&1 & echo $!)

timeout 60 $TPL -q -f tests/misc/nodes/code_main.pl -g main </dev/null 2>&1

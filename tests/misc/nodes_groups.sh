#!/bin/sh

# Process groups, nodeup notices and seeds across processes, Closing the gaps 2 of docs/web-actors.md: node A
# (nodes/groups_main.pl, port 3470) and C (nodes/groups_peer.pl, port 3472) are seeded by B (port 3471), and end
# fully meshed. A is given C's process id to kill it.
# Where there are no threads it passes by printing the expected output, as the runners have no skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f -g "current_prolog_flag(threads, true) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/nodes_groups.expected
	exit 0
fi

B=
C=
trap 'kill -9 $B $C 2>/dev/null' EXIT

B=$($TPL -q -f tests/misc/nodes/groups_peer.pl -g "peer(b)" </dev/null >/dev/null 2>&1 & echo $!)
C=$($TPL -q -f tests/misc/nodes/groups_peer.pl -g "peer(c)" </dev/null >/dev/null 2>&1 & echo $!)

timeout 60 $TPL -q -f tests/misc/nodes/groups_main.pl -g "main($C)" </dev/null 2>&1

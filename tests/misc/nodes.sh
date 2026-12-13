#!/bin/sh

# Nodes of library(actors/webnodes) as separate processes, step 3 of docs/actors-nodes-design.md: node_start/1 and
# node_stop/0, dials, readers, writers, ticks and node down, with sends only. Node A (nodes/main.pl, port 3461) drives
# B (nodes/peer.pl, port 3462) and C (port 3463, another cookie), each a tpl of its own. Where there are no threads it
# passes by printing the expected output, as the runners have no skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f -g "current_prolog_flag(threads, true) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/nodes.expected
	exit 0
fi

B=
C=
trap 'kill -9 $B $C 2>/dev/null' EXIT

timeout 30 $TPL -q -f tests/misc/nodes/lifecycle.pl -g errors </dev/null 2>&1
timeout 30 $TPL -q -f tests/misc/nodes/lifecycle.pl -g spawned_first </dev/null 2>&1

# Started from a subshell, so they aren't this shell's jobs and it says nothing when A kills B.

B=$($TPL -q -f tests/misc/nodes/peer.pl -g "peer(3462, secret)" </dev/null >/dev/null 2>&1 & echo $!)
C=$($TPL -q -f tests/misc/nodes/peer.pl -g "peer(3463, other)" </dev/null >/dev/null 2>&1 & echo $!)

timeout 50 $TPL -q -f tests/misc/nodes/main.pl -g "main($B)" </dev/null 2>&1

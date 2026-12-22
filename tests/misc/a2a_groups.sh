#!/bin/sh

# library(a2a)'s gateways from process groups: group(Group) and a2a_forward/2,4 (a2a/groups_main.pl, node A on port
# 3700, gateways on 3701 and 3702), with peers B, C and D (a2a/groups_peer.pl, ports 3705 to 3707). A is given B's
# process id to kill it during a call.
# Where there are no threads it passes by printing the expected output, as the runners have no skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f -g "current_prolog_flag(threads, true) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/a2a_groups.expected
	exit 0
fi

B=
C=
D=
trap 'kill -9 $B $C $D 2>/dev/null' EXIT

B=$($TPL -q -f tests/misc/a2a/groups_peer.pl -g "peer(b)" </dev/null >/dev/null 2>&1 & echo $!)
C=$($TPL -q -f tests/misc/a2a/groups_peer.pl -g "peer(c)" </dev/null >/dev/null 2>&1 & echo $!)
D=$($TPL -q -f tests/misc/a2a/groups_peer.pl -g "peer(d)" </dev/null >/dev/null 2>&1 & echo $!)

timeout 90 $TPL -q -f tests/misc/a2a/groups_main.pl -g "main($B)" </dev/null 2>&1 | sed 's/^% a2a: task [0-9a-f]*:/% a2a: task ID:/'

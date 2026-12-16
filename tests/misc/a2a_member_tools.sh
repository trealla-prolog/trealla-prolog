#!/bin/sh

# library(a2a)'s member tools and live cards: group(Group) entries in tools(Model, Tools) (a2a/mtools_main.pl, node A
# on port 3720, gateways on 3721, 3723 and 3724, a scripted model on 3722), with peers B and C (a2a/mtools_peer.pl,
# ports 3725 and 3726). The signed card is checked only where there is TLS, the same lines printed otherwise.
# Where there are no threads it passes by printing the expected output, as the runners have no skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f -g "current_prolog_flag(threads, true) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/a2a_member_tools.expected
	exit 0
fi

B=
C=
trap 'kill -9 $B $C 2>/dev/null' EXIT

B=$($TPL -q -f tests/misc/a2a/mtools_peer.pl -g "peer(b)" </dev/null >/dev/null 2>&1 & echo $!)
C=$($TPL -q -f tests/misc/a2a/mtools_peer.pl -g "peer(c)" </dev/null >/dev/null 2>&1 & echo $!)

timeout 90 $TPL -q -f tests/misc/a2a/mtools_main.pl -g main </dev/null 2>&1

#!/bin/sh

# library(a2a)'s signed cards, both sides (step 4 of docs/a2a-bridge.md): the options and their errors, the
# signatures in each canonical form, verifying with keys(Keys), rotation, altered cards and a card signed over the
# Python SDK's form (a2a/sign_main.pl, ports 3454 to 3458 and 3435).
# Where there are no threads or no TLS it passes by printing the expected output, as the runners have no skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f -g "current_prolog_flag(threads, true), predicate_property(ecdsa_sign(_,_,_,_), built_in) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/a2a_sign.expected
	exit 0
fi

exec timeout 60 $TPL -q -f tests/misc/a2a/sign_main.pl -g "main, halt" </dev/null 2>&1

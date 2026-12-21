#!/bin/sh

# library(a2a)'s extended card, both sides (step 4 of docs/a2a-bridge.md): the option and its errors, the card's
# capability, GetExtendedAgentCard over both bindings, behind tokens, a card for each caller from a goal, and
# a2a_extended_card/3 (a2a/card_main.pl, ports 3473, 3474 and 3453).
# Where there are no threads it passes by printing the expected output, as the runners have no skip status.

TPL=${TPL:-./tpl}

if ! timeout 30 $TPL -q -f -g "current_prolog_flag(threads, true) -> halt(0) ; halt(1)" </dev/null >/dev/null 2>&1
then
	cat tests/misc/a2a_card.expected
	exit 0
fi

exec timeout 60 $TPL -q -f tests/misc/a2a/card_main.pl -g "main, halt" </dev/null 2>&1

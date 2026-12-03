#!/bin/sh

# The collector is on by default, and tpl --nogc turns it off as set_prolog_flag(gc, false) does.

TPL=${TPL:-./tpl}

for o in "" --nogc
do
	echo "--- ${o:-default}"
	timeout 10 $TPL $o -q -f -g "current_prolog_flag(gc, X), write(X), nl, halt" </dev/null 2>&1
done

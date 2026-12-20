#!/bin/sh

# A query variable that occurs twice is flagged temporary, and that flag's bit is the ground mark of a compound:
# ground/1 took such a variable for ground, at the toplevel and in -g goals, and when(ground(X), G) ran G at once.

TPL=${TPL:-./tpl}

printf '%s\n' 'X = Y, ground(X).' '( ground(X) -> write(wrong) ; write(ok) ), nl, X = 1.' \
	'ground(X-Y), X = Y.' 'X = 1, ground(X).' \
	'use_module(library(when)).' 'when(ground(X), (write(fired), nl)), write(posted), nl, X = 1.' \
	| timeout 30 $TPL -q -f 2>&1
timeout 30 $TPL -q -f -g '( ground(X) -> write(wrong) ; write(ok) ), nl, X = Y, ( \+ ground(Y) -> write(ok) ; write(wrong) ), nl, halt' 2>&1

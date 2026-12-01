#!/bin/sh

# A -g goal that raises an exception, or does not parse, exits 2; one that fails
# exits 1, without running later goals or the toplevel; halt/1 keeps its code; as
# in SWI. A halt, in a -g goal or an initialization/1 goal, skips every later
# goal and file, as in SWI and Scryer.

TPL=${TPL:-./tpl}

# In the current directory, not mktemp: the WASM runner's wasmtime only sees '.'.

TMPPL=tmp_goal_exit_status.pl

trap "rm -f $TMPPL" EXIT

echo ':- initialization(halt(3)).' > $TMPPL

run() {
	$TPL -q "$@" < /dev/null > /dev/null 2>&1
	echo "$*: $?"
}

run -g true
run -g fail
run -g 'throw(oops)'
run -g 'atom_length(_, _)'
run -g 'catch(throw(x), _, true)'
run -g 'halt(3)'
run -g 'foo('
run -g fail -g 'halt(5)'
run -g true -g 'halt(6)'
run -g 'halt(4)' -g 'halt(7)'
run $TMPPL
run $TMPPL no_such_file.pl
run $TMPPL -g 'halt(8)'

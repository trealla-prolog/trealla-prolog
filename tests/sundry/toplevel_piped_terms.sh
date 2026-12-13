#!/bin/sh

# The toplevel reading a pipe took one query per line and stopped with
# syntax_error(unterminated) at any line not ending in a full stop, so a
# % comment line or a query over two lines ended the run (LPTP's GNU
# route, sed "s/:-//g" all.pl | prolog, couldn't be used). It now reads a
# term at a time, as SWI, GNU and Scryer do. Text with no full stop at
# the end of the input is still an error, as issue #965 wants, and the
# test checks its message.

TPL=${TPL:-./tpl}

# Each run's stderr follows its stdout, so their order doesn't hang on buffering.

run() {
	{ err=$(printf '%b' "$1" | "$TPL" -q -f 2>&1 >&3 3>&-); rc=$?; } 3>&1
	[ -n "$err" ] && printf '%s\n' "$err"
	echo "[exit $rc]"
}

run '% a comment line\nX = 1.\nY =\n  2.\n% a comment at the end\n'
run 'X = 1. Y = 2.\n'
run "X =.. [f,a]. Y = 0'. . Z = 'a. b'. W = \"\\\\x41\\\\.\".\n"
run '/* a comment. with a full stop */ X = 1. % and one after\n'
run 'read(X), write(got(X)), nl.\nfoo(bar).\nY = 2.\n'
run 'X = 1.5.\n'
run 'X = 1.'
run 'X = 1.\nTrealla = Prolog\n'
run 'Trealla = Prolog'

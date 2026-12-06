#!/bin/sh

# use_module(library(Name)) in loaded text appended the name to a fixed 4K buffer with strcat, so a name that long
# ran off the end of the stack frame (a fortified build aborted). Now it is cut short and not found; the two
# not-found warnings are counted here rather than printed, 4K each, into make test's output.

TPL=${TPL:-./tpl}

# In the current directory, not mktemp: the WASM runner's wasmtime only sees '.'.

PL=tmp_umll.pl
ERR=tmp_umll.err

trap "rm -f $PL $ERR" EXIT

cat > $PL <<'EOF'
:- initialization(main).

main :-
	length(Cs, 5000), maplist(=(a), Cs), atom_chars(Long, Cs),
	format(string(Text), ":- use_module(library(~w)).~n", [Long]),
	load_text(Text, []),
	writeln(long_name_survived),
	format(string(Text2), ":- use_module(library(~w/~w/~w/~w/~w)).~n", [Long,Long,Long,Long,Long]),
	load_text(Text2, []),
	writeln(long_path_survived).
EOF

$TPL -q -f -g halt $PL 2>$ERR
echo "not found: $(grep -c 'module file not found' $ERR), longer than the path buffer: $(awk 'length > 4200' $ERR | wc -l | tr -d ' ')"

#!/bin/sh

# An error nothing catches is followed by the calls it came through, as comments on stderr with each clause's file and
# line. The error itself, on stdout, is as it was. A caught one prints nothing, and what a cleanup, a time limit or
# another catcher does on the way out neither loses calls nor adds its own.

TPL=${TPL:-./tpl}

# In the current directory, not mktemp: the WASM runner's wasmtime only sees '.'.

TMPPL=tmp_error_trace.pl

trap "rm -f $TMPPL" EXIT

cat > $TMPPL <<'EOF'
total([], 0).
total([H|T], N) :-
	total(T, N0),
	N is N0 + H.
report(L) :- total(L, N), write(N), nl.
bad :- no_such(1), nl.
mid :- bad, nl.
last :- mid.
caught :- catch(mid, error(_, _), true), write(caught), nl.
passed :- catch(mid, other, true), nl.
again :- catch(mid, E, throw(E)), nl.
cleanup :- setup_call_cleanup(true, mid, true), nl.
fails_too :- setup_call_cleanup(true, mid, cleanup), nl.
nested :- call_cleanup(fails_too, catch(cleanup, _, true)), nl.
setup :- setup_call_cleanup(mid, true, true), nl.
atomic :- sig_atomic(nested), nl.
collect :- findall(X, (member(X, [1]), mid), _), nl.
gr --> "a", { mid }, "b", { nl }.
'odd name\n'(X) :- atom_length(X, _), nl.
run_time :- assertz((made(X) :- atom_length(X, _), nl)), made(_), nl.
deep(0) :- bad.
deep(N) :- N1 is N-1, deep(N1), nl.
ping(0) :- bad.
ping(N) :- N1 is N-1, pong(N1), nl.
pong(N) :- ping(N), nl.
calc(E) :- X is E, write(X), nl.
compare(E) :- 1 < E, nl.
EOF

for g in "report([1,2,x,4])" mid last caught passed again cleanup fails_too nested setup atomic collect \
	"gr([a,b],_)" "'odd name\\n'(_)" run_time "deep(100000)" "ping(20)" \
	"calc(exp(a))" "calc(1+foo(2))" "calc(max(1,2/0))" "calc(atom_length(a,b))" "E = [a|_], calc(E)" "compare(1+sin(b))" \
	"catch(calc(foo), _, true), mid" "X is a+1"
do
	printf '%s %s\n' --- "$g"
	$TPL -q -f $TMPPL -g "$g,halt" </dev/null 2>&1
done

echo "--- stdout only"
$TPL -q -f $TMPPL -g "mid,halt" </dev/null 2>/dev/null
exit 0

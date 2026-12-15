#!/bin/sh

# A collection can run as findall/3 retries, once its barrier is gone, and renumber the global slots below it. The
# queued solutions keep the old numbers, so the final copy, which followed them, read whichever slot now had that
# number: here X's variable came back bound to 1. With the default trigger nothing collects, and the answer is the
# same.

TPL=${TPL:-./tpl}

# In the current directory, not mktemp: the WASM runner's wasmtime only sees '.'.

TMPPL=tmp_findall_gc_renumber.pl

trap "rm -f $TMPPL" EXIT

cat > $TMPPL <<'EOF'
gar(0) :- !.
gar(N) :- g1, N1 is N-1, gar(N1).
g1 :- g2(_).
g2(X) :- X = f(_, [a,b,c,d,e,f,g,h]).
w(X) :- X = f(_).
mkb(0, []) :- !.
mkb(N, [Y|Ys]) :- mkb1(Y), N1 is N-1, mkb(N1, Ys).
mkb1(Y) :- Y = g(Z), Z = 1.
churn :- ( between(1, 50, _), length(L, 200), w(F), F = f(L), fail ; true ).
t(L, X) :- gar(200), w(X), mkb(400, Bs), findall(X, churn, L), Bs = [_|_].
run :- t(L, X), \+ \+ ( numbervars(L-X, 0, _), write_term(L-X, [numbervars(true)]), nl ).
EOF

for cells in 3000 10000; do
	TPL_GC_CELLS=$cells timeout 30 $TPL -q -f $TMPPL -g 'run, halt' </dev/null 2>&1
done

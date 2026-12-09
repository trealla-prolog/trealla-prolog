#!/bin/sh

# Issues #1201 and #1202: an answer's scan for attributed variables read global slots past g_used, where one that
# backtracking took back could still point into a global heap page since freed. Windows crashed; ASan saw it anywhere.
# The branch that fails escapes a long list into the global store, the one that succeeds a short one.

TPL=${TPL:-./tpl}

printf '%s\n' 'assertz(fill([])), assertz((fill([E|Es]) :- E = f(g(_)), fill(Es))).' 'member(N-Ok, [30000-no, 3-yes]), length(L, N), fill(L), Ok == yes.' 'X = next.' | timeout 30 $TPL -q -f 2>&1

% select/4 and selectchk/4, as SWI-Prolog's library(lists) has them: one element of a list replaced.

:- initialization(main).

first ?- select(a, [a,b,c], x, L).
   L = [x,b,c].

middle ?- select(b, [a,b,c], x, L).
   L = [a,x,c].

each ?- findall(L, select(b, [a,b,c,b], x, L), Ls).
   Ls = [[a,x,c,b],[a,b,c,x]].

absent ?- select(z, [a,b,c], x, _).
   false.

empty ?- select(a, [], x, _).
   false.

unify ?- select(f(X), [g(1),f(2),f(3)], h(X), L).
   X = 2, L = [g(1),h(2),f(3)]
;  X = 3, L = [g(1),f(2),h(3)].

back ?- select(b, L, x, [a,x,c]).
   L = [a,b,c].

which ?- findall(X-L, select(X, [a,b], y, L), Ps).
   Ps = [a-[y,b],b-[a,y]].

chk ?- selectchk(b, [a,b,c,b], x, L).
   L = [a,x,c,b].

chk_absent ?- selectchk(z, [a,b], x, _).
   false.

main :- use_module(library(quads)), run_quads.

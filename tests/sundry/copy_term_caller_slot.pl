% copy_term/2 called as a goal of another clause took its copy as a variable of that clause, which could bind the
% caller's argument instead (here Name); the copy's attributes then lived on a heap a tail call took back.

:- use_module(library(dif)).

t(Name, G) :- ( G -> R = yes ; R = no ), write(Name-R), nl.

ct(X, C, Gs) :- copy_term(X, C, Gs).

main :-
	t(plain, (copy_term(V1, W1), W1 = b, var(V1))),
	t(same_var, (copy_term(V2, W2), V2 == W2)),
	t(call, (call(copy_term(V3, W3)), W3 = b, var(V3))),
	t(compound, (copy_term(f(V4), W4), W4 = f(b), var(V4))),
	t(dup, (duplicate_term(V5, W5), W5 = b, var(V5))),
	t(nat, (copy_term_nat(V6, W6), W6 = b, var(V6))),
	t(attrs, (dif(V7, a), ct(V7, W7, [G7]), ( G7 = _:D7 -> true ; D7 = G7 ), D7 = dif(X7, a), X7 == W7)),
	t(attrs_pair, (dif(V8, U8), ct(f(V8, U8), f(W8, Z8), [G8]), ( G8 = _:D8 -> true ; D8 = G8 ),
		( D8 = dif(W8, Z8) ; D8 = dif(Z8, W8) ))),
	t(attrs_undone, (dif(V9, a), ( copy_term(V9, W9, _), fail ; true ), \+ copy_term(W9, _, [_|_]))),
	t(in_clause, cc).

cc :- copy_term(V, W), W = b, var(V).

:- initialization(main).

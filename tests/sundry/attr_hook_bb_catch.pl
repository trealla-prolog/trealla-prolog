% bb_update/3 and bb_delete/2 changed the blackboard before the hooks their match woke had run, so a refusing hook
% left the change made; catch/3 took the ball though its catcher's hooks refused it, where SWI and Scryer pass it
% on to the next catcher out.

:- use_module(library(freeze)).
:- use_module(library(dif)).

t(Name, G) :- catch((G -> R = yes ; R = no), E, R = caught(E)), write(Name-R), nl.

c1(R) :- freeze(E, fail), catch(catch(throw(x), E, R = inner), x, R = outer).
c2(R) :- freeze(E, true), catch(catch(throw(x), E, R = inner), x, R = outer).
c3(L) :- findall(Y, (freeze(E, (E = f(Y), member(Y, [1,2]))), catch(throw(f(_)), E, true)), L).
c4(R) :- dif(E, x), catch(catch(throw(x), E, R = inner), _, R = outer).
c5(R) :- dif(E, y), catch(catch(throw(x), E, R = inner), _, R = outer).
c6(R) :- freeze(E, throw(other)), catch(catch(throw(x), E, R = inner), B, R = outer(B)).
c7(R) :- freeze(E, true), catch(catch(throw(x), E, fail), x, R = outer) -> true ; R = failed.
c8(R) :- freeze(E, fail), catch(catch(catch(throw(x), E, R = inner), y, R = middle), x, R = outer).
c9(R) :- freeze(E, E == x), catch(catch(throw(x), E, R = inner), x, R = outer).

main :-
	t(update_plain, (bb_put(k1, a), bb_update(k1, a, b), bb_get(k1, b))),
	t(update_mismatch, (bb_put(k2, a), \+ bb_update(k2, x, b), bb_get(k2, a))),
	t(update_refused, (bb_put(k3, a), freeze(X3, fail), \+ bb_update(k3, X3, b), bb_get(k3, a))),
	t(update_accepted, (bb_put(k4, a), freeze(X4, true), bb_update(k4, X4, b), X4 == a, bb_get(k4, b))),
	t(update_new_uses_old, (bb_put(k5, f(1)), freeze(X5, true), bb_update(k5, f(X5), g(X5)), bb_get(k5, g(1)))),
	t(update_hook_binds, (bb_put(k6, a), freeze(X6, Y6 = done), bb_update(k6, X6, b), Y6 == done, bb_get(k6, b))),
	t(update_dif_refused, (bb_put(k7, a), dif(X7, a), \+ bb_update(k7, X7, b), bb_get(k7, a))),
	t(update_dif_accepted, (bb_put(k8, a), dif(X8, c), bb_update(k8, X8, b), bb_get(k8, b))),
	t(update_module, (bb_put(user:k9, a), freeze(X9, fail), \+ bb_update(user:k9, X9, b), bb_get(user:k9, a))),
	t(update_missing, \+ bb_update(k10, _, b)),
	t(delete_plain, (bb_put(k11, a), bb_delete(k11, a), \+ bb_get(k11, _))),
	t(delete_refused, (bb_put(k12, a), freeze(X12, fail), \+ bb_delete(k12, X12), bb_get(k12, a))),
	t(delete_accepted, (bb_put(k13, a), freeze(X13, true), bb_delete(k13, X13), X13 == a, \+ bb_get(k13, _))),
	t(delete_missing, \+ bb_delete(k14, _)),
	t(catch_refused, (c1(R1), R1 == outer)),
	t(catch_accepted, (c2(R2), R2 == inner)),
	t(catch_hook_choices, (c3(L3), L3 == [1,2])),
	t(catch_dif_refused, (c4(R4), R4 == outer)),
	t(catch_dif_accepted, (c5(R5), R5 == inner)),
	t(catch_hook_throws, (c6(R6), R6 == outer(other))),
	t(catch_recovery_fails, (c7(R7), R7 == failed)),
	t(catch_skips_middle, (c8(R8), R8 == outer)),
	t(catch_hook_checks, (c9(R9), R9 == inner)),
	t(catch_meta_refused,
		(freeze(E10, fail), catch(catch(throw(x), E10, R10 = inner), x, R10 = outer), R10 == outer)),
	t(catch_meta_accepted,
		(freeze(E11, true), catch(catch(throw(x), E11, R11 = inner), x, R11 = outer), R11 == inner)).

:- initialization(main).

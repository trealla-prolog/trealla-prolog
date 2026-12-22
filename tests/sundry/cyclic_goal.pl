% Calling a goal with no end, as X = (true,X), looped, or for (X;true) and \+ X took all memory. It raises
% representation_error(cyclic_term), as SWI does. A cycle in a goal's arguments is only data.
% The first goals here only loop where the check is missing, so a failure times out before it gets to the others.

:- use_module(library(freeze)).
:- initialization(main).

t(Name, G) :-
	catch((call(G) -> R = yes ; R = no), error(E, _), R = E),
	write(Name-R), nl.

main :-
	conj(X),
	t(call, call(X)), t(var, (true, X)), t(once, once(X)), t(ignore, ignore(X)),
	t(findall, findall(1, X, _)), t(findnsols, findnsols(2, 1, X, _)), t(bagof, bagof(1, X, _)),
	t(forall1, forall(X, true)), t(forall2, forall(true, X)),
	t(catch, catch(X, foo, true)), t(recovery, catch(throw(a), a, X)),
	t(cleanup, call_cleanup(X, true)), t(cond, (X -> true ; true)), t(then, (true -> X ; true)),
	t(calln, call(',', true, X)), t(closure, call(call, X)), t(qualified, user:X), t(woken, (freeze(V, X), V = 1)),
	t(reset, reset(X, _, _)), t(limit, limit(1, X)),
	raised_first,
	control,
	data.

conj(X) :- X = (true,X).

% Raised even where running it would never get to the part with no end

raised_first :-
	F = (fail,F), T = (true;T),
	t(fail_first, F), t(fail_cond, (F -> true ; true)), t(fail_findall, findall(1, F, _)), t(fail_qualified, user:F),
	t(true_first, call(T)).

control :-
	A = (A,true), t(left, call(A)),
	B = (fail;B), t(or, call(B)),
	Q = user:(true,Q), t(qualified_conj, call(Q)),
	N = (\+ N), t(not, call(N)), t(not_not, \+ N),
	P = (\+ (true,P)), t(not_conj, call(P)),
	Q1 = (true,user:Q1), t(conj_qualified, call(Q1)),
	C = (true->C), t(then, call(C)),
	D = (D->true), t(cond, call(D)),
	E = (true*->E), t(soft, call(E)),
	O = (O;true), t(or_left, call(O)),
	Y = (true,Z), Z = (true,Y), t(two, call(Y)).

data :-
	X = f(X), L = [a|L],
	t(atom, call((true, atom(X)))),
	t(nonvar, \+ \+ (nonvar(X), X = f(_))),
	t(findall, (findall(H, (member(_, [1,2]), L = [H|_]), Hs), Hs == [a,a])),
	t(once, once((L = [a,a|_], true))),
	G = (true,true), t(shared, call((G, G ; G))).

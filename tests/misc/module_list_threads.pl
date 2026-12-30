% A thread looking for a module stopped at one that another thread destroyed as it was looked at, and so could miss any
% after it: a call to M:G, or to what an attribute's hook returned, raised an existence error or was passed over.

:- initialization(main).
:- use_module(library(atts)).

main :-
	(	current_prolog_flag(threads, false) -> Rs = [true]
	;	findall(Id, ( between(1, 6, I), thread_create(work(I), Id) ), Ids),
		findall(R, ( member(Id, Ids), thread_join(Id, R) ), Rs0), sort(Rs0, Rs)
	),
	print(Rs), nl.

work(I) :-
	atomic_concat(m, I, M), atomic_concat(tint, I, F), Att =.. [F,1],
	format(atom(T), ":- attribute(~w/1).\nverify_attributes(_, _, [no]).\nno :- fail.\nyes.\n", [F]),
	forall(between(1, 2000, _), ( load_text(T, [module(M)]), put_atts(X, Att), hooks(100, X, M), destroy_module(M) )).

hooks(0, _, _) :- !.
hooks(K, X, M) :- ( X = 1 -> throw(hook_not_run) ; M:yes ), K1 is K-1, hooks(K1, X, M).

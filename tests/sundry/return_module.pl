% A call returned in the module its caller's frame last called in, which a later call overwrote, so a clause resumed by
% backtracking into an earlier call went on in the module of its last M:G call, here assertz/1 asserting into cm.

:- initialization(main).

show(Tag) :-
	forall(member(M, [user, cm, dm]), (findall(N, catch(M:done(Tag, N), _, fail), L), format("~w ~w: ~w~n", [Tag, M, L]))).

main :-
	assertz(cm:foo),
	assertz(dm:num(1)), assertz(dm:num(2)), assertz(dm:num(3)),
	assertz(dm:(pick(N) :- num(N))),
	assertz(dm:(compiled :- pick(N), cm:foo, assertz(done(compiled, N)), fail)),
	assertz(dm:compiled),
	assertz(dm:(called :- pick(N), G = cm:foo, call(G), assertz(done(called, N)), fail)),
	assertz(dm:called),
	assertz(dm:(moduled :- pick(N), cm:foo, '$module'(M), assertz(done(moduled, N-M)), fail)),
	assertz(dm:moduled),
	dm:compiled, show(compiled),
	dm:called, show(called),
	dm:moduled, show(moduled).

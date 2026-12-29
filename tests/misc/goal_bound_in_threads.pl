% What a goal made at run time is bound to went in the goal itself, which can be in a clause that other threads run at the
% same time: M:nl could crash. A copy is run instead once there are threads, which must still be a last call, and must not
% copy the rest of a long conjunction for each of its goals.

:- initialization(main).
:- dynamic(m1:foo/0).
m1:foo.

threads(Gs) :-
	(	current_prolog_flag(threads, true) ->
		findall(T, ( member(G, Gs), thread_create(G, T, []) ), Ts),
		forall(member(T, Ts), ( thread_join(T, S), ( S == true -> true ; writeq(S), nl ) ))
	;	true
	).

atoms(_, 0) :- !.
atoms(M, N) :- M:true, M:true, M:foo, M:true, M:true, N1 is N-1, atoms(M, N1).

% Each new predicate makes the others look their goals up again.

changes(0) :- !.
changes(N) :- atomic_concat(p, N, P), T =.. [P,1], assertz(T), abolish(P/1), N1 is N-1, changes(N1).

loop(0) :- !.
loop(N) :- N1 is N-1, functor(G, call, 2), arg(1, G, loop), arg(2, G, N1), functor(C, ',', 2), arg(1, C, true), arg(2, C, G), C.

conjunction(0, true) :- !.
conjunction(N, C) :- N1 is N-1, conjunction(N1, G), functor(C, ',', 2), arg(1, C, true), arg(2, C, G).

time_of(G, T) :- statistics(cputime, T0), many(20, G), statistics(cputime, T1), T is T1-T0.
many(N, G) :- between(1, N, _), call(G), fail.
many(_, _).

main :-
	threads([true]),
	loop(100000), statistics(max_frames, F),
	( F < 1000 -> write('loop: ok') ; write(loop-F) ), nl,
	conjunction(1000, C1), findall(C1, true, [G1]), conjunction(4000, C2), findall(C2, true, [G2]),
	time_of(G1, T1), time_of(G2, T2),
	( T2 < 8*T1+0.1 -> write('conjunction: ok') ; write(conjunction-T1-T2) ), nl,
	threads([atoms(m1, 300000), atoms(m1, 300000), atoms(m1, 300000), changes(30000)]),
	write('atoms: ok'), nl.

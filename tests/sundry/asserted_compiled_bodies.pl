% An asserted rule ran uncompiled, its if-then-else built on the heap, as did a consulted predicate big enough to be
% indexed: a loop called from a then-branch past a cut kept a frame a turn. Both now compile, as consulted rules do.
% A body built at run time, by =../2 or atom_codes/2, carries no builtin flags and may hold atoms as text.

:- initialization(main).
:- use_module(library(lists)).

:- dynamic(l1/1).
:- dynamic(l2/3).
:- dynamic(l3/1).
:- dynamic(l4/1).
:- dynamic(l5/1).

% Every atom and compound rebuilt, as data built at run time is.

strip(T, T) :- var(T), !.
strip(T, S) :- atom(T), !, atom_codes(T, Cs), atom_codes(S, Cs).
strip(T, S) :- compound(T), !, T =.. [F|As], strip(F, F1), maplist(strip, As, As1), S =.. [F1|As1].
strip(T, T).

ok_pred(ok).

body(1, X, Y, ( X > 1 -> Y = big ; Y = small )).
body(2, X, Y, ( member(Y, [1,2,3]), Y > X *-> true ; Y = none )).
body(3, X, Y, ( member(Y, [1,2,3]), Y > X, ! ; Y = 0 )).
body(4, X, Y, ( \+ X = 1, Y = ok )).
body(5, X, Y, ( forall(member(Z, [1,2]), Z > X), Y = ok )).
body(6, _, Y, ( catch((true, 1), error(E, _), true), Y = E )).
body(7, _, Y, call(member, Y, [x,y])).
body(8, _, Y, call(ok_pred, Y)).
body(9, _, Y, call(lists:member, Y, [m1,m2])).
body(10, _, Y, ( call((member(Y, [1,2]), !)), true )).
body(11, _, Y, once((member(Y, [1,2]), !))).
body(12, X, Y, ( X > 0 -> !, Y = cut ; Y = nocut )).
body(13, _, Y, ( Y = x, call((!, fail)) ; Y = y )).
body(14, _, Y, ( call((fail, 1)), Y = ok )).

run(How, I) :-
	body(I, X, Y, B), number_codes(I, Ic), atom_codes(Ia, Ic), atom_concat(How, Ia, Name),
	H =.. [Name, X, Y], Cl0 = (H :- B),
	(	How == p -> Cl = Cl0 ; strip(Cl0, Cl) ),
	assertz(Cl), H2 =.. [Name, _, last], assertz(H2), G =.. [Name, X1, Y1],
	catch(findall(X1-Y1, (member(X1, [0,1,2]), G), L), error(Err, _), L = caught(Err)),
	copy_term(L, L2), numbervars(L2, 0, _), write(How-I), write(' '), writeq(L2), nl.

setup :-
	assertz((l1(N) :- ( N > 0 -> !, N1 is N-1, l1(N1) ; fail ))), assertz(l1(_)),
	assertz((l2(N, A, R) :- ( N > 0 -> !, N1 is N-1, l2(N1, [N|A], R) ; fail ))), assertz(l2(_, A, A)),
	assertz((l3(N) :- N > 0, !, ( true -> N1 is N-1, l3(N1) ; true ))), assertz(l3(_)),
	assertz((l4(N) :- ( N > 0 -> !, N1 is N-1, ( N1 >= 0 -> l4(N1) ; true ) ; fail ))), assertz(l4(_)),
	strip((l5(N) :- ( N > 0 -> !, N1 is N-1, l5(N1) ; fail )), C5), assertz(C5), assertz(l5(_)).

% In the working directory, since consult/1 would look beside this file.

tmp_file(Name, File) :-
	working_directory(D, D),
	format(atom(File), "~s~w", [D, Name]).

% 601 clauses, past the 500 from which a predicate with rules is indexed: the last leaves the loop's call a choice

big_file(F) :-
	tmp_file('asserted_compiled_bodies_tmp.pl', F),
	setup_call_cleanup(open(F, write, S),
		(	forall(between(1, 599, K), format(S, "b(f(~w), _) :- !.~n", [K])),
			format(S, "b(N, _) :- ( N > 0 -> !, N1 is N-1, b(N1, x) ; true ).~nb(_, _).~n", [])
		),
		close(S)).

check(Name, Goal) :-
	(	call(Goal) -> R = right ; R = wrong ),
	statistics(max_frames, F),
	write(Name), write(': '), write(R),
	(	F < 1000 -> true ; write(' '), write(frames(F)) ), nl.

main :-
	forall(member(How, [p, s]), forall(body(I, _, _, _), run(How, I))),
	setup,
	check(then_cut_loop, l1(20000)),
	check(accumulator, (l2(20000, [], A2), length(A2, 20000), A2 = [1|_])),
	check(cut_before_branch, l3(20000)),
	check(nested_branch, l4(20000)),
	check(built_at_run_time, l5(20000)),
	big_file(F), consult(F), delete_file(F),
	check(indexed_consulted, b(20000, x)).

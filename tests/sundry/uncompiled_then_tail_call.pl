% A then-branch's last call reuses the frame in an asserted clause, or in a predicate too big to compile, as it does
% in a compiled one. Each loop runs 20000 times: a frame an iteration would show as max_frames of tens of thousands.

:- use_module(library(lists)).

ch :- append(_, [x|_], [a,x,b,x]).
dt :- memberchk(x, [a,x,b,x]).
qn(1). qn(2). qn(3).
rc(X) :- member(X, [1,2,3]), !.
r2(Y, X) :- X is Y * 10.
r2(Y, X) :- X is Y * 100.
thr(X) :- throw(oops(X)).

:- dynamic(a1/1). :- dynamic(a2/1). :- dynamic(a3/1). :- dynamic(a4/1). :- dynamic(a5/1). :- dynamic(a6/1).
:- dynamic(ka/3). :- dynamic(kb/3). :- dynamic(lb/2).
:- dynamic(pc/1). :- dynamic(pd/1). :- dynamic(pf/1). :- dynamic(pe/1). :- dynamic(pn/1).

load :-
	assertz((a1(0) :- !)), assertz((a1(N) :- ( dt -> N1 is N-1, a1(N1) ; true ))),
	assertz((a2(0) :- !)), assertz((a2(N) :- ( ch -> N1 is N-1, a2(N1) ; true ))),
	assertz((a3(0) :- !)), assertz((a3(N) :- ( dt -> ( dt -> N1 is N-1, a3(N1) ; true ) ; true ))),
	assertz((a4(0) :- !)), assertz((a4(N) :- ( dt -> N1 is N-1, a4(N1) ))),
	assertz((a5(0) :- !)), assertz((a5(N) :- ( dt *-> N1 is N-1, a5(N1) ; true ))),
	assertz((a6(0) :- !)), assertz((a6(N) :- ( dt, fail -> true ; dt -> N1 is N-1, a6(N1) ; true ))),
	assertz((ka(N, Acc, R) :- ( N > 0 -> N1 is N-1, ka(N1, [N|Acc], R) ; R = Acc ))),
	assertz((kb(N, X, R) :- ( N > 0 -> N1 is N-1, kb(N1, s(X), R) ; R = X ))),
	assertz((lb(N, S) :- ( N > 0 -> S1 is S + 100000000000000000000, N1 is N-1, lb(N1, S1) ; S > 0 ))),
	assertz((pc(X) :- ( true -> qn(X) ; true ))),
	assertz((pd(X) :- ( true -> rc(X) ; true ))),
	assertz(pd(9)),
	assertz((pf(X) :- ( member(Y, [1,2]) *-> r2(Y, X) ; X = none ))),
	assertz((pe(X) :- ( true -> thr(X) ; true ))),
	assertz((pn(X) :- ( X > 0 -> ( X > 5 -> qn(X) ; rc(X) ) ; X = neg ))).

% Past 500 clauses a predicate's rules are left uncompiled: bg/2's loop clause runs as an asserted one does. Loaded
% last, as consulting compiles the clauses asserted before into predicates not yet processed.

load_big :-
	findall(C, (between(1, 600, I), format(atom(C), "bg(~w, f).~n", [I])), Cs),
	atomic_list_concat(Cs, Facts),
	atom_concat(Facts, 'bg(N, loop) :- ( N > 0 -> N1 is N-1, bg(N1, loop) ; true ).\n', Text),
	load_text(Text, []).

flat(Name, Goal) :-
	( catch(Goal, E, (write(Name-E), nl, fail)) -> true ; write(Name-failed), nl ),
	statistics(max_frames, F),
	( F < 1000 -> true ; write(Name-frames(F)), nl ).

t(G) :- catch((findall(G, G, L), writeq(L)), E, (print_message(silent, E), write(caught))), nl.

main :-
	load,
	flat(lb, lb(20000, 0)),
	statistics(max_trails, Tr), ( Tr < 1000 -> true ; write(lb-trails(Tr)), nl ),
	flat(a1, a1(20000)), flat(a2, a2(20000)), flat(a3, a3(20000)), flat(a4, a4(20000)),
	flat(a5, a5(20000)), flat(a6, a6(20000)),
	flat(ka, (ka(20000, [], R1), numlist(1, 20000, L1), R1 == L1)),
	flat(kb, (kb(20000, z, R2), R2 = s(_))),
	write(loops_done), nl,
	ka(5, [], R3), writeq(R3), nl,
	kb(3, z, R4), writeq(R4), nl,
	t(pc(_)), t(pd(_)), t(pf(_)), t(pe(_)), t(pn(7)), t(pn(2)), t(pn(-1)),
	load_big, flat(bg, bg(20000, loop)), write(big_done), nl.

:- initialization(main).

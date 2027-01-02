% Continuations captured inside a condition, \+, forall/2, once/1, call/1 and the like, at random: a handler that notes each
% shift/1, or binds its variable to one answer after another, and then calls the continuation must give the trace that the
% same goal gives with the note, or a member/2, in place of the shift. So the else, and the choices a condition left before
% the shift or that the handler did, are cut when the condition succeeds, and gone back into when it fails.
% Each is run as a term and as the body of a clause, by a handler that just calls the continuation, two that do so from
% inside constructs of their own, which must go on working, and one that calls a copy of it.

:- use_module(library(lists)).
:- initialization(main).
:- dynamic([seed/1, trace/1, body/2, counted/2]).

rnd(N, R) :- retract(seed(S0)), S is (S0*1103515245+12345) mod 2147483648, assertz(seed(S)), R is (S >> 12) mod N.

note(X) :- ( var(X) -> assertz(trace(unbound)) ; assertz(trace(X)) ).

run(G) :- reset(G, Ball, Cont), resume(Ball, Cont, run).
run_open(G) :- reset(G, Ball, Cont), ( resume(Ball, Cont, run_open) *-> true ; note(no), fail ).
run_catch(G) :- reset(G, Ball, Cont), catch(resume(Ball, Cont, run_catch), none, true).
run_copy(G) :- reset(G, Ball0, Cont0), copy_term(Ball0-Cont0, Ball-Cont), resume(Ball, Cont, run_copy).

resume(_, Cont, _) :- Cont == none, !.
resume(Ball, cont(C), How) :- answer(Ball), count(shifts), G =.. [How, C], call(G).

answer(n(N)) :- note(n(N)).
answer(ch(X)) :- member(X, [1,2,3]), note(ch).

p(1, G) :- G, note(p1).
p(2, G) :- ( G -> note(p2) ; note(p2_else) ).
p(3, G) :- \+ \+ G, note(p3).
p(4, G) :- ( G *-> note(p4) ; note(p4_else) ).
p(5, G) :- once(G).
p(6, G) :- member(X, [1,2]), note(X), G.

% gen(Depth, Cut, Vars, G): Cut is cut where a ! is local to a construct, as a clause's own cuts only from where it went on

gen(0, Cut, Vs, G) :- !, rnd(13, K), rnd(3, N), rnd(3, I), nth0(I, Vs, V), leaf(K, Cut, N, V, G).
gen(D0, Cut, Vs, G) :- D is D0-1, rnd(20, K), node(K, D, Cut, Vs, G).

leaf(K, _, N, _, shift(n(N))) :- K < 2, !.
leaf(K, _, _, V, shift(ch(V))) :- K < 4, !.
leaf(4, _, _, V, note(V)).
leaf(5, _, N, V, V = N).
leaf(6, _, _, V, member(V, [1,2])).
leaf(7, _, N, V, (nonvar(V), V >= N)).
leaf(8, _, _, _, fail).
leaf(9, cut, _, _, !).
leaf(9, no, _, _, true).
leaf(10, _, N, _, note(N)).
leaf(11, _, N, V, ( var(V) -> true ; V =< N )).
leaf(12, cut, N, V, ( nonvar(V), V >= N -> ! ; true )).
leaf(12, no, _, V, member(V, [2,1])).

node(K, D, Cut, Vs, (A, B)) :- K < 5, !, gen(D, Cut, Vs, A), gen(D, Cut, Vs, B).
node(K, D, Cut, Vs, ( A -> B ; C )) :- K < 7, !, gen(D, cut, Vs, A), gen(D, Cut, Vs, B), gen(D, Cut, Vs, C).
node(K, D, Cut, Vs, ( A *-> B ; C )) :- K < 9, !, gen(D, cut, Vs, A), gen(D, Cut, Vs, B), gen(D, Cut, Vs, C).
node(9, D, Cut, Vs, ( A -> B )) :- gen(D, cut, Vs, A), gen(D, Cut, Vs, B).
node(10, D, _, Vs, \+ A) :- gen(D, cut, Vs, A).
node(11, D, _, Vs, forall(A, B)) :- gen(D, cut, Vs, A), gen(D, cut, Vs, B).
node(12, D, _, Vs, once(A)) :- gen(D, cut, Vs, A).
node(13, D, _, Vs, ignore(A)) :- gen(D, cut, Vs, A).
node(14, D, _, Vs, call(A)) :- gen(D, cut, Vs, A).
node(15, D, Cut, Vs, (A ; B)) :- gen(D, Cut, Vs, A), gen(D, Cut, Vs, B).
node(16, D, _, Vs, p(N, A)) :- rnd(6, N0), N is N0+1, gen(D, cut, Vs, A).
node(17, D, _, Vs, catch(A, none, true)) :- gen(D, cut, Vs, A).
node(18, D, Cut, Vs, user:A) :- gen(D, Cut, Vs, A).
node(19, D, Cut, Vs, (lists:user:A, user:B)) :- gen(D, Cut, Vs, A), gen(D, Cut, Vs, B).

% The same goal with its shifts answered in place

direct(V, V) :- var(V), !.
direct(shift(B), answer(B)) :- !.
direct(G, G1) :- G =.. [F|As], maplist(direct, As, Bs), G1 =.. [F|Bs].

trace_of(G, Trace) :-
	retractall(trace(_)),
	(	catch((G, fail), E, note(out(E))) -> true ; true ),
	findall(X, trace(X), Trace).

check(Round, How, Want, G, Vs, As) :-
	copy_term(G-Vs, G1-Vs1), R =.. [How, (G1, note(Vs1))],
	trace_of(R, Got0), ( How == run_open -> exclude(==(no), Got0, Got) ; Got = Got0 ),
	(	same_trace(Got, Want) -> true
	;	write(wrong(Round, How, As, G, got(Got), want(Want))), nl, count(wrong) ).

same_trace(A, B) :- \+ \+ ( copy_term(A, C), numbervars(C, 0, N), copy_term(B, D), numbervars(D, 0, N), C == D ).

round(Round) :-
	rnd(3, D0), D is D0+2, Vs = [_, _, _],
	gen(D, no, Vs, G), direct(G, G0),
	retractall(body(_, _)), assertz((body(Vs, shifts) :- G)),
	copy_term(G0-Vs, W-WVs), trace_of((W, note(WVs)), Want),
	length(Want, Len),
	(	Len > 300 -> true
	;	member(B-As, [G-term, body(Vs, shifts)-clause]), member(How, [run, run_open, run_catch, run_copy]),
		check(Round, How, Want, B, Vs, As), fail
	;	true
	).

count(K) :- ( retract(counted(K, N0)) -> true ; N0 = 0 ), N is N0+1, assertz(counted(K, N)).
counted_(K, N) :- ( counted(K, N0) -> N = N0 ; N = 0 ).

main :-
	assertz(seed(20270102)),
	forall(between(1, 6000, R), round(R)),
	counted_(wrong, W), counted_(shifts, S),
	write(wrong(W)), nl,
	(	S > 5000 -> write(enough) ; write(few(S)) ), nl.

% Continuations captured inside catch/3, at random: a handler that notes each shift/1 and then calls the continuation must
% give the trace that the same goal gives with the note in place of the shift, balls, recoveries and backtracking included.
% Each goal is run as a term and as the body of a clause, with the continuation called while what the goal left to
% backtrack into is still there, from inside another catch/3 or not, and, for those that leave nothing, with it gone.
% One thing does differ, in SWI too: a ball undoes what was done since the shift only, not the bindings or the choices made
% before it. So inside a catch/3 a goal with a shift in it has variables of its own, and leaves choices after the last only.

:- use_module(library(lists)).
:- initialization(main).
:- dynamic([seed/1, trace/1, body/2, counted/2]).

rnd(N, R) :- retract(seed(S0)), S is (S0*1103515245+12345) mod 2147483648, assertz(seed(S)), R is (S >> 12) mod N.

note(X) :- ( var(X) -> assertz(trace(unbound)) ; assertz(trace(X)) ).

run(G) :- reset(G, Ball, Cont), resume(Ball, Cont, run).
run_inside(G) :- catch(reset(G, Ball, Cont), none, true), catch(resume(Ball, Cont, run_inside), none, true).
run_once(G) :- once(reset(G, Ball, Cont)), resume(Ball, Cont, run_once).

resume(_, Cont, _) :- Cont == none, !.
resume(Ball, cont(C), How) :- note(shift(Ball)), count(shifts), G =.. [How, C], call(G).

% What the goals are made of: gen(Depth, Det, Vars, G), with Det det for goals that leave no choices

p(1, G) :- G, note(p1).
p(2, G) :- catch(G, b(_), note(p2_caught)), note(p2).
p(3, G) :- catch((note(p3_in), G, note(p3_out)), c, throw(b(9))).
p(4, G) :- catch(p(1, G), E, ( note(p4(E)), throw(E) )).
p(5, G) :- catch(catch(G, c, note(p5_c)), b(2), note(p5_b2)), note(p5).
p(6, G) :- reset(G, Ball, Cont), resume(Ball, Cont, run).

gen(0, Det, Vs, G) :- !, rnd(10, K), rnd(3, N), rnd(2, I), nth0(I, Vs, V), leaf(K, Det, N, V, G).
gen(D0, Det, Vs, G) :-
	D is D0-1, rnd(13, K), gen(D, Det, Vs, A0), gen(D, Det, Vs, B),
	(	catches(K), has_shift(A0) ->
		gen(D, det, Vs, A1), gen(D, Det, Vs, A2), direct(A2, A3), copy_term((A1, A3), A)
	;	A = A0
	),
	rnd(3, N), rnd(2, I), nth0(I, Vs, V), node(K, Det, N, V, A, B, G).

catches(K) :- memberchk(K, [4,5,6,8,9,10,12]).

has_shift(G) :- nonvar(G), ( G = shift(_) -> true ; G =.. [_|As], member(A, As), has_shift(A) -> true ).

leaf(K, _, N, _, shift(N)) :- K < 3, !.
leaf(3, _, _, V, note(V)).
leaf(4, _, N, V, V = N).
leaf(5, _, _, _, throw(c)).
leaf(6, _, N, _, throw(b(N))).
leaf(7, _, _, V, throw(b(V))).
leaf(8, _, _, _, fail).
leaf(9, det, N, _, note(N)).
leaf(9, nondet, _, V, member(V, [x,y])).

node(K, _, _, _, A, B, (A, B)) :- K < 4, !.
node(4, _, N, _, A, B, catch(A, b(N), B)).
node(5, _, _, V, A, B, catch(A, b(V), (note(V), B))).
node(6, _, _, _, A, B, catch(A, c, B)).
node(7, _, _, _, A, _, call(A)).
node(8, _, N0, _, A, _, p(N, A)) :- N is N0+1.
node(9, _, N0, _, A, _, p(N, A)) :- N is N0+4.
node(10, _, _, _, A, B, (catch(A, E, (note(E), throw(E))), B)).
node(11, _, _, V, A, B, (A, note(V), B)).
node(12, det, _, _, A, _, catch(A, _, true)).
node(12, nondet, _, _, A, B, (A ; B)).

% The same goal with its shifts noted

direct(V, V) :- var(V), !.
direct(shift(N), (note(shift(N)))) :- !.
direct(p(6, A), B) :- !, direct(A, B).
direct(p(N, A), p(N, B)) :- !, direct(A, B).
direct((A, B), (C, D)) :- !, direct(A, C), direct(B, D).
direct((A ; B), (C ; D)) :- !, direct(A, C), direct(B, D).
direct(call(A), call(B)) :- !, direct(A, B).
direct(catch(A, E, B), catch(C, E, D)) :- !, direct(A, C), direct(B, D).
direct(G, G).

trace_of(G, Vs, Trace) :-
	retractall(trace(_)),
	(	catch((G, note(Vs), fail), E, note(out(E))) -> true ; true ),
	findall(X, trace(X), Trace).

check(Round, How, Want0, G, Vs, As) :-
	copy_term(G-Vs, G1-Vs1), R =.. [How, G1],
	( How == run_once -> Goal = once(R) ; Goal = R ),
	trace_of(Goal, Vs1, Got),
	(	same_trace(Got, Want0) -> true
	;	write(wrong(Round, How, As, G, got(Got), want(Want0))), nl, count(wrong) ).

same_trace(A, B) :- \+ \+ ( copy_term(A, C), numbervars(C, 0, N), copy_term(B, D), numbervars(D, 0, N), C == D ).

round(Round) :-
	( Round mod 3 =:= 0 -> Det = det ; Det = nondet ),
	rnd(3, D0), D is D0+2, Vs = [_, _],
	gen(D, Det, Vs, G), direct(G, G0),
	retractall(body(_, _)), assertz((body(Vs, shifts) :- G)),
	copy_term(G0-Vs, W-WVs), trace_of(W, WVs, Want),
	length(Want, Len), ( Len > 300 -> true ; check_all(Det, Round, G, Vs, Want) ),
	( member(out(_), Want) -> count(raised) ; true ).

check_all(Det, Round, G, Vs, Want) :-
	(	member(B-As, [G-term, body(Vs, shifts)-clause]),
		( member(How, [run, run_inside]), check(Round, How, Want, B, Vs, As), fail ; true ),
		Det == det, direct(G, G0), copy_term(G0-Vs, W-WVs), trace_of(once(W), WVs, Once),
		check(Round, run_once, Once, B, Vs, As), fail
	;	true
	).

count(K) :- ( retract(counted(K, N0)) -> true ; N0 = 0 ), N is N0+1, assertz(counted(K, N)).
counted_(K, N) :- ( counted(K, N0) -> N = N0 ; N = 0 ).

main :-
	assertz(seed(20270102)),
	forall(between(1, 6000, R), round(R)),
	counted_(wrong, W), counted_(raised, Ra), counted_(shifts, S),
	write(wrong(W)), nl,
	(	Ra > 1000, S > 5000 -> write(enough) ; write(few(Ra, S)) ), nl.

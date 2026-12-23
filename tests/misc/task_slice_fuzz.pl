% Differential fuzz for task_time_slice: preempting a task at any goal, a
% builtin or a user one, changes nothing it computes. Random programs of user
% predicates over Peano numbers (choices, cuts, if-then-else, soft-cut,
% negation, call/N, catch/3 with throw/1, findall/3, once/1, forall/2) run
% as concurrent tasks, first unsliced and then with a 1 ms slice, and each
% task's outcome must be the same both ways. Seeded by program number: a
% mismatch prints both outcomes and keeps the program's generated predicates
% as task_slice_fuzz_<N>.pl, and check(N, Same, Answered) runs that one again.

:- initialization(main).
:- use_module(library(random)).
:- use_module(library(lists)).

programs(24).				% seeds 1..N
preds(7).					% generated predicates a program has
queries(4).					% tasks run at once, one query each
limit(3000000).				% inferences a query may take, so a runaway program ends

% ---- the fixed base every program builds on -----------------------------

below(s(N), N).
below(s(N), X) :- below(N, X).

add(z, Y, Y).
add(s(X), Y, s(Z)) :- add(X, Y, Z).

le(z, _).
le(s(X), s(Y)) :- le(X, Y).

even(z).
even(s(s(N))) :- even(N).

mem(X, [X|_]).
mem(X, [_|T]) :- mem(X, T).

% ---- generation ---------------------------------------------------------

pred_name(P, I, Name) :- format(atom(Name), "g~w_~w", [P, I]).

% A goal for G(N, X) calling predicates below I: the base ones for I = 0.

callee(P, I, Name) :-
	(	I =:= 0
	->	Name = below
	;	J is I - 1,
		random_between(0, J, K),
		pred_name(P, K, Name)
	).

body(P, I, N, X, Body) :-
	callee(P, I, A),
	callee(P, I, B),
	GA =.. [A, N, X],
	random_between(1, 17, T),
	body_(T, A, B, GA, N, X, Body).

body_(1, _, _, _, N, X, below(N, X)).
body_(2, A, _, _, N, X, (below(N, Y), G)) :- G =.. [A, Y, X].
body_(3, _, B, GA, N, X, (GA ; GB)) :- GB =.. [B, N, X].
body_(4, _, _, GA, _, _, (GA, !)).
body_(5, A, B, _, N, X, (GA -> GB ; X = N)) :- GA =.. [A, N, Y], GB =.. [B, Y, X].
body_(6, A, _, _, N, X, (\+ GA, X = N)) :- GA =.. [A, N, s(_)].
body_(7, A, _, _, N, X, (findall(Y, GA, L), mem(X, L))) :- GA =.. [A, N, Y].
body_(8, _, _, GA, _, _, catch(GA, _, fail)).
body_(9, A, _, _, N, X, call(A, N, X)).
body_(10, A, _, _, N, X, (GA, even(Y), X = Y)) :- GA =.. [A, N, Y].
body_(11, _, _, _, N, X, add(X, _, N)).
body_(12, A, B, _, N, X, (GA, GB)) :- GA =.. [A, N, Y], GB =.. [B, Y, X].
body_(13, _, _, GA, _, _, once(GA)).
body_(14, _, _, GA, _, X, (GA *-> true ; X = z)).
body_(15, A, _, _, N, X, (forall(GA, le(Y, N)), X = N)) :- GA =.. [A, N, Y].
body_(16, A, _, _, N, X, catch((GA, throw(t(Y))), t(X), true)) :- GA =.. [A, N, Y].
body_(17, A, _, _, N, X, (GA, !, X = Y ; X = N)) :- GA =.. [A, N, Y].

pred_clauses(P, I, Cls) :-
	pred_name(P, I, Name),
	random_between(1, 3, NC),
	findall((H :- B), (between(1, NC, _), H =.. [Name, N, X], body(P, I, N, X, B)), Cls).

program(P, Clauses) :-
	set_random(seed(P)),
	preds(NP),
	Last is NP - 1,
	findall(Cl, (between(0, Last, I), pred_clauses(P, I, Cls), member(Cl, Cls)), Clauses).

write_program(File, Clauses) :-
	setup_call_cleanup(open(File, write, S),
		forall(member(C, Clauses), portray_clause(S, C)),
		close(S)).

% ---- running ------------------------------------------------------------

peano(0, z) :- !.
peano(K, s(P)) :- K1 is K - 1, peano(K1, P).

pv(z, 0).
pv(s(N), V) :- pv(N, V0), V is V0 + 1.

% The query a task runs: the top predicate at a size the seed picks.

query(P, Q, Goal, X) :-
	preds(NP),
	Top is NP - 1 - (Q mod 2),
	pred_name(P, Top, Name),
	K is 10 + (P * 7 + Q * 13) mod 30,
	peano(K, N),
	G =.. [Name, M, X],
	Goal = (below(N, M), G).

checksum([], H, H).
checksum([V|Vs], H0, H) :- H1 is (H0 * 31 + V + 1) mod 1000000007, checksum(Vs, H1, H).

outcome(Goal, X, Out) :-
	limit(Limit),
	catch(
		(	call_with_inference_limit(findall(X, Goal, Xs), Limit, R)
		->	(	R == inference_limit_exceeded
			->	Out = exceeded
			;	maplist(pv, Xs, Vs), length(Vs, Len), checksum(Vs, 0, H), Out = answers(Len, H)
			)
		;	Out = failed
		),
		E, Out = caught(E)).

% Repeated until it has run about target/1 inferences, as the slice is only
% looked at every 100,000 goals. The count comes from one run outside the
% tasks, so both ways repeat it the same number of times, and every run must
% give the first one's outcome.

target(1500000).

reps(P, Q, Reps) :-
	query(P, Q, Goal, X),
	statistics(inferences, I0),
	outcome(Goal, X, _),
	statistics(inferences, I1),
	target(T),
	Reps is max(1, min(200, T // max(1, I1 - I0))).

again(1, _, _, _, true) :- !.
again(R, Goal, X, Out, Same) :-
	outcome(Goal, X, Out1),
	(	Out1 == Out
	->	R1 is R - 1,
		again(R1, Goal, X, Out, Same)
	;	Same = false(R, Out1)
	).

run_query(P, Q, Reps, Key) :-
	query(P, Q, Goal, X),
	outcome(Goal, X, Out),
	again(Reps, Goal, X, Out, Same),
	bb_put(Key, Out-Same).

key(Slice, Q, Key) :- format(atom(Key), "fuzz_~w_~w", [Slice, Q]).

run_all(P, Reps, Slice, Outs) :-
	set_prolog_flag(task_time_slice, Slice),
	forall(nth1(Q, Reps, R), (key(Slice, Q, Key), task_create(run_query(P, Q, R, Key), _))),
	task_wait,
	set_prolog_flag(task_time_slice, 0),
	findall(Q-Out, (nth1(Q, Reps, _), key(Slice, Q, Key), bb_get(Key, Out)), Outs).

answered(_-(answers(_, _)-_)).

check(P, Same, Answered) :-
	program(P, Clauses),
	format(atom(File), "task_slice_fuzz_~w.pl", [P]),
	write_program(File, Clauses),
	consult(File),
	queries(NQ),
	findall(R, (between(1, NQ, Q), reps(P, Q, R)), Reps),
	run_all(P, Reps, 0, Plain),
	run_all(P, Reps, 1, Sliced),
	include(answered, Plain, As),
	length(As, Answered),
	(	Plain == Sliced
	->	Same = true,
		delete_file(File)
	;	Same = false,
		format("program ~w differs (kept as ~w):~n  unsliced ~q~n  sliced   ~q~n", [P, File, Plain, Sliced])
	).

main :-
	programs(NP),
	findall(S-A, (between(1, NP, P), check(P, S, A)), Rs),
	findall(x, member(false-_, Rs), Bad),
	length(Bad, NBad),
	findall(A, member(_-A, Rs), As),
	sum_list(As, Answered),
	(	NBad =:= 0 -> format("task_slice_fuzz: same~n", []) ; format("task_slice_fuzz: ~w differ~n", [NBad]) ),
	queries(NQ),
	Total is NP * NQ,
	(	Answered * 3 >= Total -> format("answered: enough~n", []) ; format("answered: only ~w of ~w~n", [Answered, Total]) ).

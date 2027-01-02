% Errors raised inside tabled predicates, at random. Each round makes a
% few mutually recursive rule sets over one tabled predicate, some with a
% rule that throws on a value, then calls and changes them in turn. A
% call must raise just when a bottom-up evaluation reaches a throw, and
% must give that one's answers otherwise, whatever calls raised before
% it. Every other round has catch/3 round some of the calls: what an
% error caught halfway leaves depends on the order of evaluation, so
% there only the calls that reach no throw are compared. No call is
% ground, as one of those stops at its first proof, before a later throw.

:- use_module(library(tabling)).
:- use_module(library(lists)).

:- dynamic((r0/1, r1/1, r2/1, r3/1, r4/1) as incremental).
:- dynamic(seed/1).

:- table p/2 as incremental.

p(I, X) :- rule(I, B), run(B, X).

rule(0, B) :- r0(B).
rule(1, B) :- r1(B).
rule(2, B) :- r2(B).
rule(3, B) :- r3(B).
rule(4, B) :- r4(B).

run(fact(X), X).
run(via(J, D), X) :- p(J, Y), Y < 7, X is Y+D.
run(join(J, K), X) :- p(J, X), p(K, Y), X =:= Y.
run(bad(J, V), _) :- p(J, Y), Y =:= V, throw(bad).
run(safe(J, D), X) :- catch(p(J, Y), bad, fail), Y < 7, X is Y+D.

% The same bottom up: Rs has I-Xs for every rule set reached from the
% call so far, the whole is raised when a throw is reached.

expected(I, R) :- step([I-[]], R).

step(Rs0, R) :-
	findall(N, ( member(I-_, Rs0), rule(I, B), derive(B, I, Rs0, N) ), Ns),
	(	memberchk(raised, Ns) ->
		R = raised
	;	findall(I, ( member(I-_, Rs0) ; member(reached(I), Ns) ), Is0), sort(Is0, Is),
		findall(I-Xs, ( member(I, Is), findall(X, ( member(I-Xs0, Rs0), member(X, Xs0) ; member(I-X, Ns) ), Xs1), sort(Xs1, Xs) ), Rs),
		(	Rs == Rs0 -> R = Rs ; step(Rs, R) )
	).

derive(fact(X), I, _, I-X).
derive(via(J, D), I, Rs, N) :- derive_via(J, D, I, Rs, N).
derive(safe(J, D), I, Rs, N) :- derive_via(J, D, I, Rs, N).
derive(join(J, _), _, _, reached(J)).
derive(join(J, K), I, Rs, N) :-
	member(J-Xs, Rs), member(X, Xs),
	( N = reached(K) ; member(K-Ys, Rs), memberchk(X, Ys), N = I-X ).
derive(bad(J, _), _, _, reached(J)).
derive(bad(J, V), _, Rs, raised) :- member(J-Xs, Rs), memberchk(V, Xs).

derive_via(J, _, _, _, reached(J)).
derive_via(J, D, I, Rs, I-X) :- member(J-Xs, Rs), member(Y, Xs), Y < 7, X is Y+D.

rnd(N, R) :-
	retract(seed(S0)),
	S is (S0*1103515245+12345) mod 2147483648,
	assertz(seed(S)),
	R is (S >> 12) mod N.

random_rule(Catch, B) :-
	rnd(11, K), rnd(5, J), rnd(5, J2), rnd(3, D0), D is D0+1, rnd(8, V),
	(	K < 3 -> B = fact(D)
	;	K < 6 -> B = via(J, D)
	;	K < 7 -> B = join(J, J2)
	;	K < 9, Catch == 1 -> B = safe(J, D)
	;	K < 9 -> B = via(J, D0)
	;	B = bad(J, V)
	).

head(0, B, r0(B)).
head(1, B, r1(B)).
head(2, B, r2(B)).
head(3, B, r3(B)).
head(4, B, r4(B)).

change(Catch) :-
	rnd(5, I), rnd(2, K), head(I, Old, H),
	(	K =:= 0, findall(Old, H, Olds), Olds = [_|_] ->
		length(Olds, N), rnd(N, Ix), nth0(Ix, Olds, Old), retract(H)
	;	random_rule(Catch, B), head(I, B, H2), assertz(H2)
	).

round(Round) :-
	Catch is Round mod 2,
	forall(member(H, [r0(_), r1(_), r2(_), r3(_), r4(_)]), retractall(H)),
	( Round mod 3 =:= 0 -> abolish_all_tables ; true ),
	forall(between(1, 9, _), ( rnd(5, I), random_rule(Catch, B), head(I, B, H), assertz(H) )),
	forall(between(1, 12, N), ( call_and_check(Round, N, Catch), change(Catch) )).

call_and_check(Round, N, Catch) :-
	rnd(5, I),
	catch(( findall(X, p(I, X), Xs0), sort(Xs0, Got) ), bad, Got = raised),
	expected(I, E),
	(	E == raised -> Want = raised, count(raised) ; memberchk(I-Want, E), count(answered) ),
	(	Got == Want -> true
	;	Catch == 1, E == raised -> true
	;	write(wrong(Round, N, I, got(Got), want(Want))), nl, count(wrong),
		forall(( member(J, [0,1,2,3,4]), rule(J, B) ), ( write(J-B), nl ))
	).

:- dynamic(counted/2).

count(K) :- ( retract(counted(K, N0)) -> true ; N0 = 0 ), N is N0+1, assertz(counted(K, N)).
counted_(K, N) :- ( counted(K, N0) -> N = N0 ; N = 0 ).

main :-
	assertz(seed(20270102)),
	forall(between(1, 1500, R), round(R)),
	counted_(wrong, W), counted_(raised, Ra), counted_(answered, A),
	write(wrong(W)), nl,
	(	Ra > 1500, A > 1500 -> write(both_seen) ; write(few(Ra, A)) ), nl.

:- initialization(main).

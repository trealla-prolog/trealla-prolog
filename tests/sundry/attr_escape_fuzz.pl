% Differential fuzz for attributed variables leaving their clause. Random programs put attributes on variables in
% callee clauses, unify them with each other and with the caller's, bind some, and return them in terms, through tail
% calls, frame churn, a first clause that fails, and a choicepoint left or cut. Each program runs again with every
% callee inlined into one clause, whose frame lives while its answer is read, and the answers must be the same: the
% terms returned, and the attributes of every variable in them and of every variable those name. Attributes unify by
% union and the generator keeps a pair's sets apart, so no answer depends on which variable is bound to which. Seeded
% by program number: a mismatch keeps the program as attr_escape_fuzz_<N>.pl, and check(N, Same) runs that one again.

:- initialization((getenv('ATTR_ESCAPE_FUZZ', _) -> true ; main)).
:- use_module(library(atts)).
:- use_module(library(random)).
:- use_module(library(lists)).

:- attribute foo/1, bar/1, baz/1.

programs(400).

% A variable bound to another gives it the attributes it lacks.

verify_attributes(Var, Value, Gs) :-
	var(Value),
	!,
	carry(foo, Var, Value, Gs, Gs1),
	carry(bar, Var, Value, Gs1, Gs2),
	carry(baz, Var, Value, Gs2, []).
verify_attributes(_, _, []).

carry(A, Var, Value, [put_atts(Value, T2)|Gs], Gs) :-
	T =.. [A, X],
	get_atts(Var, T),
	!,
	T2 =.. [A, X].
carry(_, _, _, Gs, Gs).

% ---- answers ------------------------------------------------------------

att(V, A, X) :- T =.. [A, X0], ( get_atts(V, T) -> X = X0 ; X = n ).
attv(V, a(F, B, Z)) :- att(V, foo, F), att(V, bar, B), att(V, baz, Z).

% T with its variables numbered, and the attributes of each, following the variables attributes name.

answer(T, C) :-
	(	acyclic_term(T)
	->	term_variables(T, Vs0),
		close_vars(Vs0, Vs0, Vs),
		maplist(attv, Vs, As),
		acyclic_term(As)
	->	canon(T-As, Vs, C)
	;	C = cyclic
	).

close_vars([], Vs, Vs).
close_vars([V|Q], Acc, Vs) :-
	attv(V, A),
	term_variables(A, Ws),
	new_vars(Ws, Acc, New),
	append(Acc, New, Acc1),
	append(Q, New, Q1),
	close_vars(Q1, Acc1, Vs).

new_vars([], _, []).
new_vars([W|Ws], Acc, New) :- ( memberchk_eq(W, Acc) -> New = New1 ; New = [W|New1] ), new_vars(Ws, Acc, New1).

memberchk_eq(X, [Y|Ys]) :- ( X == Y -> true ; memberchk_eq(X, Ys) ).

index_eq(X, [Y|Ys], I0, I) :- ( X == Y -> I = I0 ; I1 is I0 + 1, index_eq(X, Ys, I1, I) ).

canon(X, Vs, v(I)) :- var(X), !, index_eq(X, Vs, 0, I).
canon(X, Vs, C) :- X =.. [F|As], canon_list(As, Vs, Cs), C =.. [F|Cs].

canon_list([], _, []).
canon_list([A|As], Vs, [C|Cs]) :- canon(A, Vs, C), canon_list(As, Vs, Cs).

churn(0, z) :- !.
churn(N, s(A, B, C)) :- N > 0, A = a, B = b, N1 is N - 1, churn(N1, C).

mk(R, T) :- R = T.

% ---- generation ---------------------------------------------------------

% A scope: s(Next, Ids, Parent, Atts, Bound), variables numbered, Parent Id-Id as union-find, Atts Root-Names, Bound
% the roots bound or left to a callee, which no later goal touches.

chance(P) :- random_between(1, 100, R), R =< P.

pick(X, L) :- length(L, N), N > 0, random_between(1, N, I), nth1(I, L, X).

shuffle([], []) :- !.
shuffle(L, [X|Xs]) :- length(L, N), random_between(1, N, I), nth1(I, L, X, Rest), shuffle(Rest, Xs).

root(Par, X, R) :- memberchk(X-P, Par), ( P == X -> R = X ; root(Par, P, R) ).

atts_of(s(_, _, Par, At, _), X, As) :- root(Par, X, R), ( memberchk(R-As0, At) -> As = As0 ; As = [] ).

unbound(s(_, Ids, Par, _, Bd), Us) :- findall(I, (member(I, Ids), root(Par, I, R), \+ memberchk(R, Bd)), Us).

set_atts(At0, R, As, [R-As|At]) :- ( select(R-_, At0, At) -> true ; At = At0 ).

add_att(S0, X, A, s(N, Ids, Par, At, Bd)) :-
	S0 = s(N, Ids, Par, At0, Bd),
	root(Par, X, R),
	atts_of(S0, X, As),
	set_atts(At0, R, [A|As], At).

bind_root(s(N, Ids, Par, At, Bd), X, s(N, Ids, Par, At, [R|Bd])) :- root(Par, X, R).

new_id(s(N, Ids, Par, At, Bd), N, s(N1, Ids1, [N-N|Par], At, Bd)) :- N1 is N + 1, append(Ids, [N], Ids1).

gen_term(S, D, T) :- ( D < 2 -> random_between(0, 5, K) ; random_between(0, 2, K) ), gen_term(K, S, D, T).

gen_term(0, _, _, T) :- pick(T, [a, b, []]).
gen_term(K, s(_, Ids, _, _, _), _, v(I)) :- K >= 1, K =< 2, pick(I, Ids).
gen_term(3, S, D, s(T)) :- D1 is D + 1, gen_term(S, D1, T).
gen_term(4, S, D, [A|B]) :- D1 is D + 1, gen_term(S, D1, A), gen_term(S, D1, B).
gen_term(5, S, D, A-B) :- D1 is D + 1, gen_term(S, D1, A), gen_term(S, D1, B).

body(S0, D, Ops, S, Cs0, Cs) :- random_between(2, 7, N), ops(N, S0, D, Ops, S, Cs0, Cs).

ops(0, S, _, [], S, Cs, Cs) :- !.
ops(N, S0, D, Ops, S, Cs0, Cs) :-
	random_between(0, 10, K),
	(	op(K, S0, D, Op, S1, Cs0, Cs1)
	->	Ops = [Op|Ops1]
	;	S1 = S0, Cs1 = Cs0, Ops = Ops1
	),
	N1 is N - 1,
	ops(N1, S1, D, Ops1, S, Cs1, Cs).

op(K, S0, _, put(V, A, T), S, Cs, Cs) :-
	K =< 3,
	unbound(S0, Us),
	Us \== [],
	pick(V, Us),
	atts_of(S0, V, Has),
	subtract([foo, bar, baz], Has, Free),
	Free \== [],
	pick(A, Free),
	gen_term(S0, 0, T),
	add_att(S0, V, A, S).
op(K, S0, _, unify(X, Y), S, Cs, Cs) :-
	K >= 4, K =< 6,
	unbound(S0, Us),
	shuffle(Us, [V, W|_]),
	S0 = s(N, Ids, Par, At0, Bd),
	root(Par, V, RV),
	root(Par, W, RW),
	RV \== RW,
	atts_of(S0, V, AV),
	atts_of(S0, W, AW),
	\+ (member(A, AV), memberchk(A, AW)),
	select(RV-RV, Par, Par1),
	append(AV, AW, AU),
	set_atts(At0, RW, AU, At1),
	( select(RV-_, At1, At) -> true ; At = At1 ),
	S = s(N, Ids, [RV-RW|Par1], At, Bd),
	( chance(50) -> X = V, Y = W ; X = W, Y = V ).
op(7, S0, _, bind(V, X), S, Cs, Cs) :-
	chance(30),
	unbound(S0, Us),
	Us \== [],
	pick(V, Us),
	pick(X, [a, b]),
	bind_root(S0, V, S).
op(8, S0, D, call(I, Args, O), S, Cs0, Cs) :-
	D < 2,
	callee(S0, D, I, Args, S1, Cs0, Cs),
	new_id(S1, O, S2),
	bind_root(S2, O, S).
op(9, S, _, churn(K), S, Cs, Cs) :-
	random_between(1, 3, K).
op(10, S0, _, get(V, A, W), S, Cs, Cs) :-
	unbound(S0, Us),
	findall(U, (member(U, Us), atts_of(S0, U, [_|_])), Has),
	pick(V, Has),
	atts_of(S0, V, As),
	pick(A, As),
	new_id(S0, W, S1),
	bind_root(S1, W, S).

% A callee of up to three of the scope's variables: heads 1..NA, locals after, 0 its output. What it does to them the
% caller doesn't follow, so they are bound from then on.

callee(S0, D, I, Args, S, Cs0, Cs) :-
	S0 = s(_, Ids, _, _, _),
	length(Ids, L),
	random_between(0, 3, NA0),
	NA is min(NA0, L),
	shuffle(Ids, Perm),
	length(Args, NA),
	append(Args, _, Perm),
	random_between(1, 4, NL),
	inner_scope(S0, Args, NL, Inner0),
	D1 is D + 1,
	body(Inner0, D1, Ops0, Inner1, Cs0, Cs1),
	gen_term(Inner1, 0, OT),
	random_between(0, 2, Shape),
	place_out(Shape, OT, Ops0, Ops1),
	tail(Inner1, D1, Ops1, Ops, Inner, Cs1, Cs2),
	random_between(0, 5, Mode),
	junk(Mode, Inner0, Ops, Junk, Cs2),
	Inner = s(Next, _, _, _, _),
	length(Cs2, Len),
	I is Len + 1,
	Cs = [callee(I, NA, Next, Mode, Junk, Ops)|Cs2],
	bind_all(Args, S0, S).

bind_all([], S, S).
bind_all([A|As], S0, S) :- bind_root(S0, A, S1), bind_all(As, S1, S).

inner_scope(S0, Args, NL, s(Next, Ids, Par, At, Bd)) :-
	length(Args, NA),
	Last is NA + NL,
	Next is Last + 1,
	numlist(1, Last, Ids),
	S0 = s(_, _, Par0, _, Bd0),
	findall(H-R, (nth1(H, Args, A), root(Par0, A, R)), HRs),
	heads(HRs, HRs, S0, Bd0, Par1, At, Bd),
	findall(L-L, (between(1, Last, L), L > NA), Locals),
	append(Par1, Locals, Par).

% A head is its own root unless an earlier head is the same caller variable.

heads([], _, _, _, [], [], []).
heads([H-R|HRs], All, S0, Bd0, [H-P|Par], At, Bd) :-
	(	member(H0-R0, All), R0 == R, H0 < H
	->	P = H0, At = At1, Bd = Bd1
	;	P = H,
		atts_of(S0, R, As),
		At = [H-As|At1],
		( memberchk(R, Bd0) -> Bd = [H|Bd1] ; Bd = Bd1 )
	),
	heads(HRs, All, S0, Bd0, Par, At1, Bd1).

place_out(0, T, Ops, Ops1) :- append(Ops, [out(T)], Ops1).
place_out(1, T, Ops, Ops1) :- length(Ops, N), random_between(0, N, K), length(P, K), append(P, S, Ops), append(P, [out(T)|S], Ops1).
place_out(2, T, Ops, Ops1) :- append(Ops, [out(r(T))], Ops1).

tail(S0, D, Ops0, Ops, S, Cs0, Cs) :-
	(	D < 2, chance(30)
	->	callee(S0, D, I, Args, S1, Cs0, Cs),
		new_id(S1, O, S),
		append(Ops0, [call(I, Args, O)], Ops)
	;	chance(30)
	->	append(Ops0, [true], Ops), S = S0, Cs = Cs0
	;	Ops = Ops0, S = S0, Cs = Cs0
	).

% A first clause that does some of it and fails, or where a cut goes.

junk(1, Inner0, _, junk(Next, Ops), Cs) :-
	!,
	Inner0 = s(N0, Ids0, Par0, At0, Bd0),
	Next is N0 + 3,
	Last is Next - 1,
	numlist(N0, Last, New),
	append(Ids0, New, Ids),
	findall(L-L, member(L, New), Locals),
	append(Par0, Locals, Par),
	body(s(Next, Ids, Par, At0, Bd0), 3, Ops, _, Cs, _).
junk(3, _, Ops, cut(K), _) :-
	!,
	length(Ops, N),
	random_between(0, N, K).
junk(_, _, _, none, _).

program(P, prog(Next, Ops, Cs, Tail)) :-
	set_random(seed(P)),
	random_between(1, 3, NT),
	numlist(1, NT, Ids),
	findall(I-I, member(I, Ids), Par),
	Next0 is NT + 1,
	body(s(Next0, Ids, Par, [], []), 0, Ops0, S1, [], Cs0),
	op(8, S1, 0, Call, S, Cs0, Cs),
	append(Ops0, [Call], Ops),
	S = s(Next, _, _, _, _),
	( chance(50) -> Tail = mk ; Tail = eq ).

% ---- rendering ----------------------------------------------------------

pname(P, I, Name) :- format(atom(Name), "k_~w_~w", [P, I]).

env(Next, Env) :- Last is Next - 1, findall(I-_, between(0, Last, I), Env).

var_of(Env, I, V) :- memberchk(I-V, Env).

term(Env, v(I), V) :- !, var_of(Env, I, V).
term(Env, T, X) :- T =.. [F|As], maplist(term(Env), As, Xs), X =.. [F|Xs].

conj([], true).
conj([G], G) :- !.
conj([G|Gs], (G, C)) :- conj(Gs, C).

% The goals for Ops: calls to the callees' clauses, or with Cs given, the callees inlined.

goals(Ops, Env, Way, G) :- maplist(goal(Env, Way), Ops, Gs), conj(Gs, G).

goal(Env, _, put(V, A, T), put_atts(X, AT)) :- var_of(Env, V, X), term(Env, T, Y), AT =.. [A, Y].
goal(Env, _, unify(V, W), X = Y) :- var_of(Env, V, X), var_of(Env, W, Y).
goal(Env, _, bind(V, A), X = A) :- var_of(Env, V, X).
goal(_, _, churn(K), churn(K, _)).
goal(_, _, true, true).
goal(Env, _, get(V, A, W), get_atts(X, AT)) :- var_of(Env, V, X), var_of(Env, W, Y), AT =.. [A, Y].
goal(Env, _, out(T), O = X) :- var_of(Env, 0, O), term(Env, T, X).
goal(Env, called(P), call(I, Args, Out), G) :-
	pname(P, I, Name),
	maplist(var_of(Env), Args, Xs),
	var_of(Env, Out, O),
	append(Xs, [O], As),
	G =.. [Name|As].
goal(Env, inline(Cs), call(I, Args, Out), G) :-
	memberchk(callee(I, NA, Next, Mode, Junk, Ops), Cs),
	maplist(var_of(Env), Args, Xs),
	var_of(Env, Out, O),
	callee_env(Next, NA, Xs, O, CEnv),
	goals(Ops, CEnv, inline(Cs), Body),
	(	Mode =:= 1
	->	Junk = junk(JNext, JOps),
		callee_env(JNext, NA, Xs, O, JEnv),
		goals(JOps, JEnv, inline(Cs), JG),
		G = ((JG, O = j, fail) ; Body)
	;	Mode =:= 2
	->	G = (Body ; fail)
	;	Mode =:= 3
	->	Junk = cut(K),
		split_at(K, Ops, Pre, Post),
		goals(Pre, CEnv, inline(Cs), G1),
		goals(Post, CEnv, inline(Cs), G2),
		G = (G1 -> G2 ; fail)
	;	G = Body
	).

split_at(K, Ops, Pre, Post) :- length(Pre, K), append(Pre, Post, Ops).

callee_env(Next, NA, Xs, O, Env) :-
	env(Next, Env),
	var_of(Env, 0, O),
	numlist(1, NA, Hs),
	maplist(var_of(Env), Hs, Xs).

callee_clauses(P, callee(I, NA, Next, Mode, Junk, Ops), Cls) :-
	pname(P, I, Name),
	callee_env(Next, NA, Xs, O, Env),
	append(Xs, [O], As),
	H =.. [Name|As],
	goals(Ops, Env, called(P), B),
	(	Mode =:= 1
	->	Junk = junk(JNext, JOps),
		callee_env(JNext, NA, Xs, O, JEnv),
		goals(JOps, JEnv, called(P), JB),
		Cls = [(H :- JB, O = j, fail), (H :- B)]
	;	Mode =:= 2
	->	Cls = [(H :- B), (H :- fail)]
	;	Mode =:= 3
	->	Junk = cut(K),
		split_at(K, Ops, Pre, Post),
		goals(Pre, Env, called(P), B1),
		goals(Post, Env, called(P), B2),
		Cls = [(H :- B1, !, B2), (H :- fail)]
	;	Cls = [(H :- B)]
	).

% t_P returns the program's variables in a term, r_P inlines everything and reads its answer itself.

clauses(P, prog(Next, Ops, Cs, Tail), [TCl, RCl|Cls]) :-
	format(atom(T), "t_~w", [P]),
	format(atom(R), "r_~w", [P]),
	env(Next, Env1),
	Last is Next - 1,
	findall(I, between(1, Last, I), Ids),
	maplist(var_of(Env1), Ids, Vs1),
	goals(Ops, Env1, called(P), B1),
	V1 =.. [t|Vs1],
	( Tail == mk -> Ret = mk(X1, V1) ; Ret = (X1 = V1) ),
	TH =.. [T, X1],
	TCl = (TH :- B1, Ret),
	env(Next, Env2),
	maplist(var_of(Env2), Ids, Vs2),
	goals(Ops, Env2, inline(Cs), B2),
	V2 =.. [t|Vs2],
	RH =.. [R, C2],
	RCl = (RH :- B2, answer(V2, C2)),
	maplist(callee_clauses(P), Cs, Clss),
	append(Clss, Cls).

write_program(File, Clauses) :-
	setup_call_cleanup(open(File, write, S),
		forall(member(C, Clauses), portray_clause(S, C)),
		close(S)).

% ---- running ------------------------------------------------------------

% A dangling reference can make a run loop: the limit ends it as a difference.

outcome(G, C, Out) :-
	catch(
		(	call_with_inference_limit(G, 1000000, R)
		->	( R == inference_limit_exceeded -> Out = exceeded ; Out = C )
		;	Out = failed
		),
		E, Out = caught(E)).

check(P, Same) :-
	program(P, Prog),
	clauses(P, Prog, Clauses),
	format(atom(File), "attr_escape_fuzz_~w.pl", [P]),
	write_program(File, Clauses),
	consult(File),
	format(atom(T), "t_~w", [P]),
	format(atom(R), "r_~w", [P]),
	TG =.. [T, X],
	RG =.. [R, C2],
	outcome((TG, churn(3, _), answer(X, C1)), C1, Returned),
	outcome(RG, C2, Inlined),
	(	Returned =@= Inlined
	->	Same = true,
		delete_file(File)
	;	Same = false,
		format("program ~w differs (kept as ~w):~n  returned ~q~n  inlined  ~q~n", [P, File, Returned, Inlined])
	).

main :-
	programs(NP),
	findall(S, (between(1, NP, P), check(P, S)), Ss),
	findall(x, member(false, Ss), Bad),
	length(Bad, NBad),
	(	NBad =:= 0 -> format("attr_escape_fuzz: same~n", []) ; format("attr_escape_fuzz: ~w differ~n", [NBad]) ).

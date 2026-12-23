% Differential fuzz for collapse_cut_frame() with attributed variables. A cut
% that drops its clause's own choicepoint moves the current frame down over the
% dead frames of the calls that ended there, after copying out what it refers
% to in them, attributed variables included. Random tail-recursive loops of
% that shape put freeze/2, dif/2 and when/2 on their own variables, the
% caller's and an accumulator's, bind and unify them before and after the cut,
% and call =../2, functor/3, copy_term/2, findall/3 and facts that leave
% choicepoints or don't. Each loop runs at a few sizes, and its answers (each
% variable probed by \+ \+ bindings, and copy_term/3's residual goals) must be
% those of the same loop with a goal after each recursive call, where no frame
% below is dead and nothing collapses. Seeded by program number: a mismatch
% keeps the program as collapse_attr_fuzz_<N>.pl, and check(N, Same, Answered)
% runs that one again (check_or_fault/3 as main does, a failure or throw being
% a difference too). A program that hangs, as a dangling reference into a
% freed frame can make it, leaves its file behind. A few fixed loops must then
% keep their frames flat, or a frame a turn in linear time: a cut gives up at
% once in a frame holding an attributed variable, and walks down only as far
% as the first frame holding one.
%
% With COLLAPSE_FUZZ set, loading runs nothing, for these entry points:
%   check(N, Same, Answered)   one program, as main runs it
%   emit(From, To, Dir)        each program as a standalone file in Dir, p_N.pl
%                              for Trealla and p_N_swi.pl for SWI-Prolog, whose
%                              main/0 prints P lines (probes) and, on Trealla,
%                              R lines (residual goals), to compare across systems
%   frames(From, To)           frames each program's loop grows by at N = 1000

:- initialization(main).
:- use_module(library(random)).
:- use_module(library(lists)).
:- use_module(library(dif)).
:- use_module(library(freeze)).
:- use_module(library(when)).

programs(300).				% seeds 1..N
answers(12).				% answers of a run compared, the first ones

% ---- support every program uses, compiled here and written into emitted files

support([
	fz_f(a), fz_f(b), fz_f(1),
	fz_two(1), fz_two(2),
	fz_d(a),
	fz_k,
	fz_mk(V, w(V, _)),
	(fz_dl(V, l(L)) :- dif(L, V)),
	fz_init(0, _),
	(fz_init(1, C) :- dif(C, z)),
	(fz_init(2, C) :- freeze(C, C \== z)),
	(fz_init(3, C) :- when(nonvar(C), C \== alt)),
	fz_init(4, c0),
	(fz_runs(G, I, N, As) :- fz_answers(M), findall(A, limit(M, fz_one(G, I, N, A)), As)),
	(fz_one(G, I, N, A) :- catch((fz_init(I, C), call(G, N, [], L, C), fz_report(L-C, A)), _, A = ex)),
	(fz_report(T, a(r(S, Ps, Qs), R)) :-
		term_variables(T, Vs), fz_skel(T, Vs, S), fz_first(30, Vs, Ws),
		fz_probes(Ws, Ps), fz_pairs(Ws, Qs), fz_res(T, R)),
	(fz_skel(T, Vs, S) :- var(T), !, fz_vindex(Vs, T, 1, I), S = v(I)),
	(fz_skel(T, _, T) :- atomic(T), !),
	(fz_skel(T, Vs, S) :- T =.. [F|As], fz_skels(As, Vs, Ss), S =.. [F|Ss]),
	fz_skels([], _, []),
	(fz_skels([A|As], Vs, [S|Ss]) :- fz_skel(A, Vs, S), fz_skels(As, Vs, Ss)),
	(fz_vindex([V|Vs], T, I0, I) :- (V == T -> I = I0 ; I1 is I0 + 1, fz_vindex(Vs, T, I1, I))),
	fz_first(_, [], []),
	(fz_first(K, [V|Vs], Ws) :- (K =:= 0 -> Ws = [] ; K1 is K - 1, Ws = [V|Ws1], fz_first(K1, Vs, Ws1))),
	(fz_try(G, R) :- catch((\+ \+ G -> R = s ; R = f), _, R = e)),
	fz_probes([], []),
	(fz_probes([V|Vs], [P|Ps]) :-
		fz_try(V = a, R1), fz_try(V = b, R2), fz_try(V = 1, R3),
		fz_try(V = z, R4), fz_try(V = alt, R5), fz_try(V = f(_), R6),
		atom_chars(P, [R1, R2, R3, R4, R5, R6]), fz_probes(Vs, Ps)),
	fz_pairs([], []),
	(fz_pairs([V|Vs], Qs) :- fz_pairs_(Vs, V, V, Qs)),
	fz_pairs_([], _, _, []),
	(fz_pairs_([W|Ws], F, V, [Q|Qs]) :-
		fz_try(V = W, R1), fz_try((V = a, W = b), R2), fz_try((V = a, W = a), R3),
		fz_try(F = W, R4), fz_try((F = 1, W = 1), R5),
		atom_chars(Q, [R1, R2, R3, R4, R5]), fz_pairs_(Ws, F, W, Qs)),
	% Residual goals, Trealla's own form: the term's variables numbered as in the skeleton, others anonymous.
	(fz_res(T, R) :-
		(	current_prolog_flag(dialect, trealla)
		->	copy_term(T, C, Gs), term_variables(C, Vs), fz_number(Vs, 1),
			term_variables(Gs, Us), fz_anon(Us), msort(Gs, R)
		;	R = none
		)),
	fz_number([], _),
	(fz_number([V|Vs], I) :- V = v(I), I1 is I + 1, fz_number(Vs, I1)),
	fz_anon([]),
	(fz_anon([u|Us]) :- fz_anon(Us)),
	fz_ps([], []),
	(fz_ps([A|As], [P|Ps]) :- (A = a(P, _) -> true ; P = A), fz_ps(As, Ps)),
	fz_rs([], []),
	(fz_rs([A|As], [R|Rs]) :- (A = a(_, R) -> true ; R = A), fz_rs(As, Rs)),
	(fz_main :-
		fz_prog(G, I, Ns),
		forall(member(N, Ns),
			(	fz_runs(G, I, N, As), fz_ps(As, Ps), fz_rs(As, Rs),
				format('P ~w ~q~n', [N, Ps]),
				(current_prolog_flag(dialect, trealla) -> format('R ~w ~q~n', [N, Rs]) ; true)
			)))
]).

fz_answers(N) :- answers(N).

% At the base case, with measuring on, the frames in use then.

fz_base_hook :-
	(	bb_get(fz_measure, true)
	->	statistics(frames, F),
		bb_put(fz_frames, F)
	;	true
	).

setup_support :-
	support(Cls),
	File = 'collapse_attr_fuzz_support.pl',
	write_clauses(File, [], Cls),
	consult(File),
	delete_file(File),
	bb_put(fz_measure, false).

write_clauses(File, Lines, Cls) :-
	setup_call_cleanup(open(File, write, S),
		(	forall(member(L, Lines), format(S, "~w~n", [L])),
			forall(member(C, Cls), portray_clause(S, C))
		),
		close(S)).

% ---- generation ---------------------------------------------------------

pick(L, X) :- length(L, N), random_between(1, N, I), nth1(I, L, X).

chance(P) :- random_between(1, 100, R), R =< P.

% Another of Vs than V, as they are distinct variables when generated.

pick_other(Vs, V, W) :-
	findall(I, (nth1(I, Vs, U), U \== V), Is),
	(	Is == []
	->	W = V
	;	pick(Is, I), nth1(I, Vs, W)
	).

% A goal over variables Vs, with the variables it adds and a tag for its kind.

goal(Vs, C0, N, G, Tag, New) :-
	pick([1,1,1,1,2,2,2,3,3,4,4,4,4,4,5,5,5,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22], K),
	(	K =:= 15
	->	pick_other(Vs, C0, V)		% a findall/3 copy of the caller's term each time would double it
	;	pick(Vs, V)
	),
	pick_other(Vs, V, W),
	goal_(K, V, W, N, G, Tag, New).

goal_(1, V, _, _, dif(V, C), dif_c, []) :- pick([a, 1, z, alt], C).
goal_(2, V, W, _, dif(V, W), dif_vv, []).
goal_(3, V, W, _, dif(f(V, W), f(a, b)), dif_f, []).
goal_(4, V, W, _, freeze(V, G), Tag, []) :-
	pick([true-frz_true, (V \== b)-frz_test, atomic(V)-frz_test, unify_with_occurs_check(W, V)-frz_bind,
		fz_f(V)-frz_call, (V \== a -> true ; W = c)-frz_ite], G-Tag).
goal_(5, V, W, _, when(C, G), Tag, []) :-
	pick([nonvar(V)-when_nv, ground(V-W)-when_gr, (nonvar(V) ; nonvar(W))-when_or, (nonvar(V), nonvar(W))-when_and], C-Tag),
	pick([true, (V \== b), (W \== a), fz_d(W)], G).
goal_(6, V, _, _, V = C, bind_c, []) :- pick([a, b, 1], C).
goal_(7, V, W, _, unify_with_occurs_check(V, W), bind_vv, []).
goal_(8, V, W, _, unify_with_occurs_check(V, s(W)), bind_s, []).
goal_(9, V, _, _, fz_f(V), call_nd, []).
goal_(10, V, _, _, fz_d(V), call_det, []).
goal_(11, V, W, _, T =.. [h, V, W], univ, [T]).
goal_(12, V, _, _, (functor(T, h, 2), arg(1, T, V)), functor, [T]).
goal_(13, V, W, _, '$copy'(V-W, T), copy, [T]).
goal_(14, _, _, _, '$findall'(Q, fz_f(Q), T), findall_g, [T]).
goal_(15, V, _, _, '$findall'(V-Q, fz_two(Q), T), findall_v, [T]).
goal_(16, _, _, N, (N mod 3 =\= 0), test_n, []).
goal_(17, V, _, _, (\+ V = a), neg, []).
goal_(18, V, _, N, (N mod 2 =:= 0 -> V = b ; true), ite, []).
goal_(19, V, _, _, once(fz_f(V)), once, []).
goal_(20, V, _, _, fz_mk(V, T), call_mk, [T]).
goal_(21, V, _, _, fz_dl(V, T), call_dl, [T]).
goal_(22, V, W, _, (var(V) -> dif(V, W) ; true), var_test, []).

% K goals, the variables grown as they add some, tagged by phase. Vs0 starts with the caller's term C0.

goals(0, Vs, Vs, _, _, [], []) :- !.
goals(K, [C0|Vs0], Vs, N, Ph, [G|Gs], [Ph-Tag|Tags]) :-
	goal([C0|Vs0], C0, N, G, Tag, New),
	append([C0|Vs0], New, Vs1),
	K1 is K - 1,
	goals(K1, Vs1, Vs, N, Ph, Gs, Tags).

conj([], true).
conj([G], G) :- !.
conj([G|Gs], (G, C)) :- conj(Gs, C).

conj_list([], B, B).
conj_list([G|Gs], B, (G, C)) :- conj_list(Gs, B, C).

acc_item(_, _, A0, A0, acc_none) :- chance(20), !.
acc_item(Vs, N, A0, [I|A0], Tag) :-
	pick(Vs, V),
	pick_other(Vs, V, W),
	pick([V-acc_var, f(V, W)-acc_f, (V-W)-acc_pair, n(N)-acc_n], I-Tag).

% The caller's term passed on, or a variable of the clause, or both: that one a fresh one, as one holding C0 would
% double it each time.

carry(Vs, Fresh, C0, C1, Tag) :-
	pick(Vs, V),
	pick(Fresh, F),
	pick([C0-carry_same, V-carry_var, f(F, C0)-carry_f], C1-Tag).

base_clause(1, ('$g'(0, A, A, _) :- !, fz_base_hook), base_cut).
base_clause(2, ('$g'(0, A, A, C) :- !, fz_base_hook, C = z), base_bind).
base_clause(3, ('$g'(0, A, A, _) :- fz_base_hook), base_nocut).
base_clause(4, ('$g'(0, A, [e|A], C) :- !, fz_base_hook, fz_two(C)), base_nd).

last_clause(1, ('$g'(_, _, _, _) :- fail), last_fail).
last_clause(2, ('$g'(N, A0, A, C) :- N > 0, N1 is N - 1, '$rec'(g, [N1, [k|A0], A, C])), last_rec).
last_clause(3, ('$g'(N, A, A, C) :- N > 0, C = alt), last_bind).
last_clause(4, ('$g'(N, A0, A, C) :- N > 0, dif(D, C), N1 is N - 1, '$rec'(g, [N1, [D|A0], A, D])), last_dif).

% The helper the loop may recurse through, its frame as dead as the loop's.

helper(Cls, [helper|Tags]) :-
	Head = '$h'(N, A0, A, C),
	random_between(0, 2, K),
	goals(K, [C, U], Vs, N, helper, Gs, Tags0),
	pick([A0, [U|A0]], A1),
	pick(Vs, C1),
	Rec = '$rec'(g, [N, A1, A, C1]),
	(	chance(40)
	->	conj_list(Gs, (!, Rec), Body),
		Cls = [(Head :- Body), ('$h'(_, _, _, _) :- fail)],
		Tags = [helper_cut|Tags0]
	;	conj_list(Gs, Rec, Body),
		Cls = [(Head :- Body)],
		Tags = Tags0
	).

program(P, prog(Ns, Init, Clauses, Tags)) :-
	set_random(seed(P)),
	random_between(0, 4, Init),
	random_between(1, 4, BK),
	base_clause(BK, Base, BTag),
	pick([0, 1, 1, 2, 2, 3], KPre),
	random_between(0, 3, KPost),
	Head = '$g'(N, A0, A, C0),
	goals(KPre, [C0, X, Y, Z], Vs1, N, pre, Pre, PreTags),
	goals(KPost, Vs1, Vs2, N, post, Post, PostTags),
	acc_item(Vs2, N, A0, A1, ATag),
	carry(Vs2, [X, Y, Z], C0, C1, CTag),
	(	chance(30)
	->	helper(HCls, HTags),
		Rec = '$rec'(h, [N1, A1, A, C1])
	;	HCls = [], HTags = [],
		Rec = '$rec'(g, [N1, A1, A, C1])
	),
	append(Pre, [!|Post], Gs0),
	append(Gs0, [N1 is N - 1], Gs),
	conj_list([N > 0|Gs], Rec, Body),
	random_between(1, 4, LK),
	last_clause(LK, Last, LTag),
	append([[Base, (Head :- Body), Last], HCls], Clauses),
	append([[BTag, LTag, ATag, CTag], PreTags, PostTags, HTags], Tags),
	(	CTag == carry_f
	->	Ns = [0, 1, 2, 3]				% a dif/2 on a deeper nest blows up in dif.pl, collapse or not
	;	(memberchk(post-call_nd, Tags) ; memberchk(helper-call_nd, Tags) ; LK =:= 4 ; BK =:= 4)
	->	random_between(4, 6, K1),
		random_between(7, 8, K2),
		Ns = [0, 1, 3, K1, K2]
	;	random_between(4, 9, K1),
		random_between(10, 20, K2),
		Ns = [0, 1, 3, K1, K2]
	).

% ---- rendering: names for the seed, the variant, and the dialect --------

pred_name(P, g, plain, Name) :- format(atom(Name), "g_~w", [P]).
pred_name(P, h, plain, Name) :- format(atom(Name), "h_~w", [P]).
pred_name(P, g, k, Name) :- format(atom(Name), "gk_~w", [P]).
pred_name(P, h, k, Name) :- format(atom(Name), "hk_~w", [P]).

render_clause(D, Var, P, (H0 :- B0), (H :- B)) :-
	H0 =.. [F0|Args],
	(F0 == '$g' -> Which = g ; Which = h),
	pred_name(P, Which, Var, F),
	H =.. [F|Args],
	render(D, Var, P, B0, B).

render(D, Var, P, (A0, B0), (A, B)) :- !, render(D, Var, P, A0, A), render(D, Var, P, B0, B).
render(D, Var, P, (C0 -> T0 ; E0), (C -> T ; E)) :- !,
	render(D, Var, P, C0, C), render(D, Var, P, T0, T), render(D, Var, P, E0, E).
render(_, Var, P, '$rec'(Which, Args), G) :- !,
	pred_name(P, Which, Var, F),
	G0 =.. [F|Args],
	(Var == k -> G = (G0, fz_k) ; G = G0).
render(swi, _, _, '$copy'(A, B), copy_term_nat(A, B)) :- !.
render(_, _, _, '$copy'(A, B), copy_term(A, B)) :- !.
render(swi, _, _, '$findall'(T, G, L), (findall(T, G, L0), copy_term_nat(L0, L))) :- !.
render(_, _, _, '$findall'(T, G, L), findall(T, G, L)) :- !.
render(_, _, _, G, G).

% ---- running here: the loop against its variant -------------------------

file_name(P, File) :- format(atom(File), "collapse_attr_fuzz_~w.pl", [P]).

load_program(P, Prog) :-
	program(P, Prog),
	Prog = prog(_, _, Clauses, _),
	findall(C, (member(C0, Clauses), render_clause(tpl, plain, P, C0, C)), Plain),
	findall(C, (member(C0, Clauses), render_clause(tpl, k, P, C0, C)), K),
	append(Plain, K, All),
	file_name(P, File),
	write_clauses(File, [], All),
	consult(File).

answered(As) :- member(a(_, _), As), !.

% Both ways at each size. No time limit: the faults found so far loop in C, where call_with_time_limit/2 can't stop
% them, so a hang ends the run instead, under the test harness's own timeout.

check(P, Same, Answered) :-
	load_program(P, prog(Ns, Init, _, _)),
	pred_name(P, g, plain, G),
	pred_name(P, g, k, GK),
	findall(N-(As-Bs), (member(N, Ns), fz_runs(G, Init, N, As), fz_runs(GK, Init, N, Bs)), Rs),
	last(Rs, _-(Last-_)),
	(answered(Last) -> Answered = 1 ; Answered = 0),
	file_name(P, File),
	(	forall(member(_-(As-Bs), Rs), As == Bs)
	->	Same = true,
		delete_file(File)
	;	Same = false,
		format("program ~w differs (kept as ~w):~n", [P, File]),
		forall((member(N-(As-Bs), Rs), As \== Bs),
			format("  N = ~w~n  collapsing ~q~n  variant    ~q~n", [N, As, Bs]))
	).

% A program whose runs fail or throw, past fz_one/4's catch, as an engine fault can make them, differs too.

check_or_fault(P, Same, Answered) :-
	(	catch(check(P, Same0, Answered0), E, true)
	->	(	var(E)
		->	Same = Same0, Answered = Answered0
		;	Same = false, Answered = 0,
			file_name(P, File),
			format("program ~w threw (kept as ~w):~n  ~q~n", [P, File, E])
		)
	;	Same = false, Answered = 0,
		file_name(P, File),
		format("program ~w failed (kept as ~w)~n", [P, File])
	).

% ---- frame flatness ------------------------------------------------------

% Loops a cut collapses each turn with attributed variables about. The flat ones bind their variable before the cut, or
% make one only in the first turn, whose frame the later cuts move down to; the rest keep one unbound a turn, at its
% cut or passed on, and so a frame a turn, which no cut walks past.

sh_gb(0, A, A) :- !, fz_base_hook.
sh_gb(N, A, R) :- N > 0, dif(X, 1), X = 2, !, N1 is N-1, sh_gb(N1, s(A), R).
sh_gb(_, _, _) :- fail.

sh_gs(0, A, A) :- !, fz_base_hook.
sh_gs(N, A, R) :- N > 0, ( A == z -> freeze(X, true), A1 = f(X) ; A1 = A ), !, N1 is N-1, sh_gs(N1, A1, R).
sh_gs(_, _, _) :- fail.

sh_gf(0, X, X) :- !, fz_base_hook.
sh_gf(N, X0, X) :- N > 0, !, freeze(V, true), N1 is N-1, sh_gf(N1, [V|X0], X).
sh_gf(_, _, _) :- fail.

sh_gz(0, A, A) :- !, fz_base_hook.
sh_gz(N, A, R) :- N > 0, dif(X, 1), !, X = 2, N1 is N-1, sh_gz(N1, s(A), R).
sh_gz(_, _, _) :- fail.

sh_gw(0, A, A) :- !, fz_base_hook.
sh_gw(N, A, R) :- N > 0, when(nonvar(X), X \== b), !, N1 is N-1, sh_gw(N1, [f(X)|A], R).
sh_gw(_, _, _) :- fail.

sh_gd(0, A, A) :- !, fz_base_hook.
sh_gd(N, C, R) :- N > 0, !, dif(X, a), N1 is N-1, sh_gd(N1, X-C, R).
sh_gd(_, _, _) :- fail.

sh_gm(0, A, A) :- !, fz_base_hook.
sh_gm(N, A, R) :- N > 0, freeze(X, true), !, N1 is N-1, sh_gm2(N1, [X|A], R).
sh_gm(_, _, _) :- fail.
sh_gm2(N, A, R) :- dif(Y, a), sh_gm(N, [Y|A], R).

flat_shapes([sh_gb, sh_gs]).
kept_shapes([sh_gf, sh_gz, sh_gw, sh_gd, sh_gm]).

% Frames the loop grows by, from its call to its base case, or none if it doesn't get there in 30 s, and its CPU time.

growth(Goal, Growth, Time) :-
	bb_put(fz_frames, none),
	bb_put(fz_measure, true),
	statistics(frames, F0),
	statistics(cputime, T0),
	(	catch(call_with_time_limit(30, once(Goal)), _, fail)
	->	true
	;	true
	),
	statistics(cputime, T1),
	Time is T1 - T0,
	bb_put(fz_measure, false),
	bb_get(fz_frames, F1),
	(F1 == none -> Growth = none ; Growth is F1 - F0).

flat(Shape) :-
	growth(call(Shape, 20000, z, _), G, _),
	integer(G),
	G < 100.

% A frame a turn at most, and four times the turns in well under 16 times the time, which a cut walking every frame
% kept would take: a ratio, as the time itself varies by machine and build.

kept(Shape) :-
	N = 50000,
	growth(call(Shape, N, z, _), _, T1),
	N4 is 4 * N,
	growth(call(Shape, N4, z, _), G, T4),
	integer(G),
	G =< 2 * N4 + 100,
	T4 =< 8 * T1 + 0.1.

frames(From, To) :-
	forall(between(From, To, P),
		(	load_program(P, prog(_, Init, _, Tags)),
			file_name(P, File), delete_file(File),
			pred_name(P, g, plain, G),
			growth((fz_init(Init, C), call(G, 1000, [], _, C)), Growth, _),
			sort(Tags, Ts),
			format("frames ~w ~w ~q~n", [P, Growth, Ts])
		)).

% ---- emitting standalone programs ---------------------------------------

emit(From, To, Dir) :-
	forall(between(From, To, P), emit_one(P, Dir)).

emit_one(P, Dir) :-
	program(P, prog(Ns, Init, Clauses, _)),
	support(Sup),
	pred_name(P, g, plain, G),
	forall(member(D-Suffix, [tpl-'', swi-'_swi']),
		(	findall(C, (member(C0, Clauses), render_clause(D, plain, P, C0, C)), Cls),
			answers(M),
			append([Sup, [fz_answers(M), fz_base_hook, fz_prog(G, Init, Ns), (main :- fz_main)], Cls], All),
			format(atom(File), "~w/p_~w~w.pl", [Dir, P, Suffix]),
			format(atom(Title), "% collapse_attr_fuzz program ~w", [P]),
			write_clauses(File, [Title, ':- if(current_prolog_flag(dialect, swi)).', ':- else.',
				':- use_module(library(freeze)).', ':- endif.', ':- use_module(library(dif)).',
				':- use_module(library(when)).', ':- use_module(library(lists)).'], All)
		)).

% ---- main ---------------------------------------------------------------

main :-
	setup_support,
	(	getenv('COLLAPSE_FUZZ', _)
	->	true
	;	run_all
	).

run_all :-
	programs(NP),
	findall(S-A, (between(1, NP, P), check_or_fault(P, S, A)), Rs),
	findall(x, member(false-_, Rs), Bad),
	length(Bad, NBad),
	findall(A, member(_-A, Rs), As),
	sum_list(As, Answered),
	(	NBad =:= 0 -> format("collapse_attr_fuzz: same~n", []) ; format("collapse_attr_fuzz: ~w differ~n", [NBad]) ),
	(	Answered * 3 >= NP -> format("answered: enough~n", []) ; format("answered: only ~w of ~w~n", [Answered, NP]) ),
	flat_shapes(Shapes),
	exclude(flat, Shapes, Grow),
	kept_shapes(Kept),
	exclude(kept, Kept, Slow),
	append(Grow, Slow, NotFlat),
	(	NotFlat == [] -> format("flat: yes~n", []) ; format("flat: grows in ~w~n", [NotFlat]) ).

:- use_module(library(error)).
:- use_module(library(lists)).
:- use_module(library(iso_ext)).
:- use_module(library(gensym)).

:- dynamic(atexit/0).
:- help(halt, [iso(true)]).

halt :-
	ignore(atexit),
	'$halt'.

:- help(halt(+integer), [iso(true)]).

halt(Status) :-
	ignore(atexit),
	'$halt'(Status).

:- help(term_variables(+term,-list,?tail), [iso(false)]).

term_variables(P1, P2, P3) :-
	term_variables(P1, P4),
	append(P4, P3, P2).

:- help(rational(+term,-integer,-integer), [iso(false)]).

rational(X, N, D) :-
	rational(X),
	N is numerator(X),
	D is denominator(X).

length(Xs0, N) :-
   '$skip_max_list'(M, N, Xs0,Xs),
   !,
   (  Xs == [] -> N = M
   ;  nonvar(Xs) -> var(N), Xs = [_|_], resource_error(finite_memory, length/2)
   ;  nonvar(N) -> R is N-M, length_rundown(Xs, R)
   ;  N == Xs -> failingvarskip(Xs), resource_error(finite_memory, length/2)
   ;  length_addendum(Xs, N, M)
   ).
length(_, N) :-
   integer(N), !,
   domain_error(not_less_than_zero, N, length/2).
length(_, N) :-
   type_error(integer, N, length/2).

length_rundown(Xs, 0) :- !, Xs = [].
length_rundown(Vs, N) :-
    '$unattributed_var'(Vs), % unconstrained
    !,
    '$det_length_rundown'(Vs, N).
length_rundown([_|Xs], N) :- % force unification
    N1 is N-1,
    length(Xs, N1). % maybe some new info on Xs

failingvarskip(Xs) :-
    '$unattributed_var'(Xs), % unconstrained
    !.
failingvarskip([_|Xs0]) :- % force unification
    '$skip_max_list'(_, _, Xs0,Xs),
    (  nonvar(Xs) -> Xs = [_|_]
	 ;  failingvarskip(Xs)
    ).

length_addendum([], N, N).
length_addendum([_|Xs], N, M) :-
    M1 is M + 1,
    length_addendum(Xs, N, M1).

:- help(length(?term,?integer), [iso(false), desc('Number of elements in list.')]).

% Blackboard predicates. The raw ops ('$bb_put' etc) store a flat
% copy of a term, dropping variable attributes. These wrappers use
% copy_term/3 to residualize attribute goals, store them alongside the
% term, and call them again on retrieval so attributes (eg. freeze/2,
% dif/2, clp(Z) domains) survive the blackboard. Terms without
% attributed variables take the raw path unchanged.

bb_b_put(K, T) :-
	'$bb_b_put'(K, '$bb'(T)).

% Attributed variables inside T survive the blackboard: '$bb_put' stores
% an augmented image carrying the raw attributes of every reachable
% attributed variable (transitively, through attribute values too) and
% '$bb_get' re-attaches them to the freshly imported variables. This is
% done natively - see bif_bboard.c.

bb_put(K, T) :-
	'$bb_put'(K, '$bb'(T)).

bb_get(K, T) :-
	'$bb_get'(K, '$bb'(T)).

bb_delete(K, T) :-
	'$bb_delete'(K, '$bb'(T), Hooked),
	(	Hooked == true -> '$bb_delete'(K, '$bb'(T), commit)
	;	true
	).

% call_with_inference_limit/3 as SWI has it: Result is ! for a deterministic
% success, true with choicepoints left, inference_limit_exceeded when the
% limit is hit, which the innermost call reports. A limit set inside another
% is the smaller of the two; the outer one is back on exit, failure, an
% exception, and the goal's own again when it is retried.

:- help(call_with_inference_limit(:callable,+integer,-term), [iso(false)]).
:- meta_predicate(call_with_inference_limit(0,+,-)).

call_with_inference_limit(G, L, R) :-
	must_be(L, integer, call_with_inference_limit/3, _),
	(	L < 0 ->
		throw(error(domain_error(not_less_than_zero, L), call_with_inference_limit/3))
	;	L =:= 0 ->
		R = inference_limit_exceeded
	;	'$inference_limit'(Old),
		catch('$cwil'(G, L, Old, R), E, '$cwil_caught'(E, Old, R))
	).

% G is charged only for its own goals: the count starts inside
% call_cleanup/2 right before G, pauses when G exits, keeping what is left,
% and resumes with that if G is retried.

'$cwil'(G, L, Old, R) :-
	(	call_cleanup(('$start_inference_limit'(L, Old, _), G), Det = true),
		'$pause_inference_limit'(Old, Rest)
	;	'$set_inference_limit'(Old), fail
	),
	(	Det == true ->
		!, R = !
	;	(	R = true
		;	'$start_inference_limit'(Rest, Old, _), fail
		)
	).

'$cwil_caught'(E, Old, R) :-
	'$restore_inference_limit'(Old),
	(	E == '$inference_limit_exceeded' -> R = inference_limit_exceeded ; throw(E) ).

% retractall/1 once a match woke an attribute hook: retract/1 runs the hooks clause by clause and keeps the clauses
% they refuse.

'$retractall_hooked'(M, H) :-
	(	retract(M:(H :- _)), fail
	;	true
	).

% in_temporary_module(?Module, :Setup, :Goal) as in SWI's library(modules):
% Setup, then Goal, run in a module made for them, a fresh one if Module is
% unbound, which goes when Goal is done, as setup_call_cleanup/3 has it.
% SWI resolves Setup and Goal in the caller and runs them in Module's
% context; here they run as Module:Setup and Module:Goal. destroy_module/1
% empties a module: its clauses, operators and blackboard go and its name
% is free again, though what is needed to keep stale references safe stays.

:- help(in_temporary_module(?atom,:callable,:callable), [iso(false)]).
:- help(destroy_module(+atom), [iso(false)]).

in_temporary_module(M, Setup, Goal) :-
	(	var(M) ->
		'$fresh_module'(M)
	;	must_be(M, atom, in_temporary_module/3, _)
	),
	setup_call_cleanup(
		'$create_module'(M),
		(	call(M:Setup) -> call(M:Goal) ),
		'$destroy_module'(M)).

destroy_module(M) :-
	must_be(M, atom, destroy_module/1, _),
	'$destroy_module'(M).

'$fresh_module'(M) :-
	flag('$tmp_module', N, N+1),
	format(atom(M0), '$tmp_module_~d', [N]),
	(	current_module(M0) -> '$fresh_module'(M) ; M = M0 ).

% flag/3 as SWI has it. New is an atom or is evaluated; '$flag_cas' only
% sets it if no other thread got in first, else this retries from a fresh read.

:- help(flag(+term,?term,+term), [iso(false)]).

flag(Key, Old, New) :-
	repeat,
	'$flag_get'(Key, V0),
	(	Old = V0 ->
		(atom(New) -> V = New ; V is New),
		'$flag_cas'(Key, V0, V),
		!
	;	!, fail
	).

% SWI's global variables, which are the calling thread's own.

:- help(b_setval(+atom,+term), [iso(false)]).
:- help(nb_setval(+atom,+term), [iso(false)]).
:- help(b_getval(+atom,?term), [iso(false)]).
:- help(nb_getval(+atom,?term), [iso(false)]).

b_setval(K, V) :- '$gvar_put'(K, '$bb'(V), true).
nb_setval(K, V) :- '$gvar_put'(K, '$bb'(V), false).
b_getval(K, V) :- '$gvar_get'(K, '$bb'(V)).
nb_getval(K, V) :- '$gvar_get'(K, '$bb'(V)).

:- help(nb_current(?atom,?term), [iso(false)]).
:- help(nb_delete(+atom), [iso(false)]).

nb_current(K, V) :-
	(	atom(K) -> catch('$gvar_get'(K, '$bb'(V)), error(existence_error(_, _), _), fail)
	;	var(K) -> '$gvar_keys'(Ks),
		member(K, Ks),
		'$gvar_get'(K, '$bb'(V))
	;	throw(error(type_error(atom, K), nb_current/2))
	).

nb_delete(K) :- '$gvar_del'(K).

% SWI's, though with no compound of arity zero here, f() being a syntax error.

:- help(compound_name_arity(?compound,?atomic,?integer), [iso(false)]).
:- help(compound_name_arguments(?compound,?atomic,?list), [iso(false)]).

compound_name_arity(C, N, A) :-
	(	nonvar(C) -> must_be(C, compound, compound_name_arity/3, _), functor(C, N, A)
	;	must_be(N, atomic, compound_name_arity/3, _),
		must_be(A, integer, compound_name_arity/3, _),
		(	A > 0 -> functor(C, N, A)
		;	throw(error(domain_error(not_less_than_one, A), compound_name_arity/3))
		)
	).

compound_name_arguments(C, N, Args) :-
	(	nonvar(C) -> must_be(C, compound, compound_name_arguments/3, _), C =.. [N|Args]
	;	must_be(N, atomic, compound_name_arguments/3, _),
		must_be(Args, list, compound_name_arguments/3, _),
		(	Args = [_|_] -> C =.. [N|Args]
		;	throw(error(domain_error(non_empty_list, Args), compound_name_arguments/3))
		)
	).

% name/2 and atom_to_term/3 as SWI has them. name/2 makes a number of what
% reads as one, in Trealla's syntax, though not of text starting with
% layout, or with a minus and then layout, as SWI doesn't.

:- help(name(?atomic,?list), [iso(false)]).
:- help(atom_to_term(+atomic,-term,-list), [iso(false)]).

name(X, Cs) :-
	var(X), !,
	(	var(Cs) -> throw(error(instantiation_error, name/2)) ; true ),
	'$text_codes'(Cs, Codes),
	atom_codes(A, Codes),
	(	'$name_number'(Codes, N) -> X = N ; X = A ).
name(X, Cs) :-
	(	number(X) -> number_codes(X, Codes)
	;	atom(X) -> atom_codes(X, Codes)
	;	'$list_text'(X, A) -> atom_codes(A, Codes)
	;	throw(error(type_error(atomic, X), name/2))
	),
	Cs = Codes.

% The atom of a string, or of the list of characters or codes equal to it

'$list_text'(T, A) :- '$string'(T), !, atom_chars(A, T).
'$list_text'(T, A) :- T = [_|_], catch('$text_atom'(T, A, _), _, fail).

'$text_codes'([C|Cs], Codes) :-
	atom(C), !,
	atom_chars(A, [C|Cs]),
	atom_codes(A, Codes).
'$text_codes'(Codes, Codes).

'$name_number'([C|Cs], N) :-
	C > 0' ,
	\+ (C =:= 0'-, Cs = [D|_], D =< 0' ),
	'$number_start'([C|Cs]),
	catch(number_codes(N, [C|Cs]), error(syntax_error(_), _), fail).

% Only text starting with a digit, a minus, a comment, layout or a non-ASCII character (number_codes/2 skips Unicode spaces)
% can read as a number; name/2 and atom_number/2 skip the rest, and the syntax error number_codes/2 would throw.

'$number_start'([C|Cs]) :-
	(	C >= 0'0, C =< 0'9 -> true
	;	C =:= 0'- -> Cs = [_|_]
	;	C =:= 0'/ -> Cs = [0'*|_]
	;	C =:= 0'% -> true
	;	0'  >= C -> true
	;	C > 0x7F
	).

atom_to_term(A, T, Bs) :-
	(	var(A) -> throw(error(instantiation_error, atom_to_term/3))
	;	atom(A) -> Text = A
	;	number(A) -> format(atom(Text), "~w", [A])
	;	'$list_text'(A, Text) -> true
	;	throw(error(type_error(string, A), atom_to_term/3))
	),
	atom_codes(Text, Codes),
	(	\+ (member(C, Codes), C > 0' ) ->
		throw(error(syntax_error(end_of_string), atom_to_term/3))
	;	true
	),
	read_term_from_atom(Text, T, [variable_names(Bs)]).

:- help(=@=(+term,+term), [iso(false)]).
:- help(\=@=(+term,+term), [iso(false)]).

A =@= B :- variant(A, B).
A \=@= B :- \+ variant(A, B).

bb_update(K, O, N) :-
	'$bb_update'(K, '$bb'(O), '$bb'(N), Hooked),
	(	Hooked == true -> '$bb_update'(K, '$bb'(O), '$bb'(N), commit)
	;	true
	).

:- help(writeln(+term), [iso(false),deprecated(true)]).
:- help(writeln(+stream,+term), [iso(false),deprecated(true)]).

writeln(T) :- write_term(T,[nl(true),numbervars(true)]).		% SWI-compatible: write/1 then nl/0
writeln(S, T) :- write_term(S,T,[nl(true),numbervars(true)]).		% SWI-compatible

:- help(predicate_property(+callable,+term), [iso(true)]).

read_from_chars(Cs, T) :-
    read_term_from_chars(Cs, T, []).

:- help(read_from_chars(+chars,?term), [iso(false)]).

% Legacy, as in SWI's library(backcomp) (LPTP's SWI adapter uses it)

concat_atom(L, A) :- atomic_list_concat(L, A).
concat_atom(L, Sep, A) :- atomic_list_concat(L, Sep, A).

:- help(concat_atom(+list,?atom), [iso(false)]).
:- help(concat_atom(?list,+atomic,?atom), [iso(false)]).

% Qualified with the caller's module, as in SWI, for a module's own view.

:- meta_predicate(predicate_property(:, ?)).

% An unbound head enumerates as in SWI: system:H the public builtins,
% M:H the predicates M defines or imports, a bare H those of user.

predicate_property(P, A) :-
	var(P), var(A), !,				% Logtalk's commons_predicate_property_2_16
	throw(error(instantiation_error, predicate_property/2)).
predicate_property(P, A) :-
	strip_module(P, _, _),				% refuses P = m:P, which has no head to find
	'$unbound_head'(P, M, H), !,
	'$check_property'(A, M:H),
	(	var(M) -> current_module(M) ; true ),
	'$visible_head'(M, H),
	'$head_property'(M:H, A).
predicate_property(P, A) :-
	'$head_property'(P, A).

% Not by predicate_property/2 itself, which would take the head of :/2 for another M:H.
% The (-->)/2 guard has no properties, as current_predicate/1 doesn't see it.

'$head_property'(P, _) :-
	strip_module(P, M, H), nonvar(H), H = (_-->_),
	\+ current_predicate(M:(-->)/2), !,
	fail.
'$head_property'(P, A) :-
	nonvar(P), atom(A), \+ '$derived_property'(A), A \== iso, !,
	must_be(P, callable, predicate_property/2, _),
	'$legacy_predicate_property'(P, A).
'$head_property'(P, A) :-
	'$load_properties',
	'$check_property'(A, P),
	must_be(P, callable, predicate_property/2, _),
	(	var(A) ->
		(	'$recorded_property'(P, A)
		;	'$derived_property'(A), '$derived_property'(A, P)
		)
	;	'$derived_property'(A) -> '$derived_property'(A, P)
	;	'$recorded_property'(P, A)
	).

'$check_property'(A, _) :- var(A), !.
'$check_property'(A, P) :-
	Controls = [
		built_in,choice_construct,
		discontiguous,private,static,
		dynamic,foreign,multifile,thread_local,
		meta_predicate(_),imported_from(_),template(_),
		iso,visible,tabled,tabled(_),incremental,
		defined,interpreted,number_of_clauses(_),number_of_rules(_)
		],
	(	memberchk(A, Controls) ->
		true
	;	throw(error(domain_error(predicate_property, A), P))
	).

% A bare variable reaches here unqualified; in a:b:H the innermost module counts.

'$unbound_head'(P, user, P) :- var(P), !.
'$unbound_head'(_:P, M, H) :- nonvar(P), P = _:_, !, '$unbound_head'(P, M, H).
'$unbound_head'(M:H, M, H) :- var(H).

'$visible_head'(system, H) :- !,
	'$builtin_indicators'(L0),
	sort(L0, L),
	member(N/Ar, L),
	functor(H, N, Ar).
'$visible_head'(M, H) :-
	current_predicate(M:N/Ar),
	functor(H, N, Ar).

'$recorded_property'(system:P, A) :- !,
	'$recorded_property'(user:P, A).	% system has no operators to read them with
'$recorded_property'(M:P, A) :- !,
	M:'$load_properties',			% each module has its own, made on first use
	functor(P, N, Ar), M:'$predicate_property'(N/Ar, predicate, A).
'$recorded_property'(P, A) :-
	functor(P, N, Ar), '$predicate_property'(N/Ar, predicate, A).

% Properties worked out from the predicate itself rather than recorded.

'$derived_property'(defined).
'$derived_property'(interpreted).
'$derived_property'(number_of_clauses(_)).
'$derived_property'(number_of_rules(_)).
'$derived_property'(tabled).
'$derived_property'(tabled(_)).
'$derived_property'(incremental).

'$derived_property'(defined, P) :-
	once((	'$legacy_predicate_property'(P, built_in)
		;	'$predicate_home'(P, H), '$predicate_counts'(H, _, _)
		;	'$legacy_predicate_property'(P, multifile)
		)).
'$derived_property'(interpreted, P) :-
	'$predicate_home'(P, H),
	'$predicate_counts'(H, _, _), !.
'$derived_property'(number_of_clauses(N), P) :-
	'$predicate_home'(P, H),
	'$predicate_counts'(H, N, _).
'$derived_property'(number_of_rules(N), P) :-
	'$predicate_home'(P, H),
	'$predicate_counts'(H, _, N).

% Tabling's, as SWI's: tabled(variant) for every table, tabled(incremental)
% and tabled(shared) as declared, and incremental for a dynamic one too.

'$derived_property'(tabled, P) :-
	'$tabling_modes'(P, _).
'$derived_property'(tabled(Mode), P) :-
	'$tabling_modes'(P, Modes),
	member(Mode, Modes).
'$derived_property'(incremental, P) :-
	(	'$tabling_modes'(P, Modes), memberchk(incremental, Modes)
	->	true
	;	'$legacy_predicate_property'(P, incremental)
	).

'$tabling_modes'(P, Modes) :-
	current_module(tabling),
	tabling:'$tbl_pred_modes'(P, Modes).

% The module that defines P, if imported, else the one it was asked in.

'$predicate_home'(M:P, H) :- !,
	(	predicate_property(M:P, imported_from(M2)) -> H = M2:P ; H = M:P ).
'$predicate_home'(P, H) :-
	(	predicate_property(P, imported_from(M2)) -> H = M2:P ; H = P ).

:- help(evaluable_property(+callable,+term), [iso(true)]).

evaluable_property(P, A) :-
	nonvar(P), atom(A), !,
	must_be(P, callable, evaluable_property/2, _),
	'$legacy_evaluable_property'(P, A).
evaluable_property(P, A) :-
	'$load_properties',
	(	var(A) ->
		true
	; 	(Controls = [iso,built_in,static,dynamic,template(_),template(_,_)],
			(memberchk(A, Controls) ->
				true
			;	(
				must_be(A, callable, evaluable_property/2, _),
				throw(error(domain_error(evaluable_property, A), P))
				)
			)
		)
	),
	must_be(P, callable, evaluable_property/2, _),
	(	P = (M:P2) ->
		functor(P2, N, Ar), M:'$predicate_property'(N/Ar, function, A)
	;	functor(P, N, Ar), '$predicate_property'(N/Ar, function, A)
	).

:- help(current_prolog_flag(+callable,+term), [iso(true)]).

current_prolog_flag(P, A) :-
	nonvar(P), !,
	'$legacy_current_prolog_flag'(P, A).
current_prolog_flag(P, A) :-
	'$load_flags',
	'$current_prolog_flag'(P, A).

:- help(argv(-list), [iso(false)]).
:- help(raw_argv(-list), [iso(false)]).

argv(L) :- current_prolog_flag(argv, L).
raw_argv(L) :- current_prolog_flag(raw_argv, L).

% A catcher's match with the ball woke these hooks: if they refuse it, the next catcher out gets the ball.

'$catch_hook'(Ball) :-
	(	'$post_unify_hook' *-> true
	;	throw(Ball)
	).

'$post_unify_hook' :-
	'$undo_trail'(Vars, State),
	process_vars_(Vars, [], Goals),
	'$redo_trail'(State),
	maplist(call, Goals).

% A receive's hooks, run as once/1 as SWI's thread_get_message/2 runs them.

'$post_unify_hook_once' :-
	'$post_unify_hook',
	!.

process_vars_([], Goals, Goals).
process_vars_([Var-Val|Vars], SoFar, Goals) :-
	'$attributes'(Var, Atts),
	atts_modules_(Atts, Ms0),
	sort(Ms0, Ms),								% a hook is its module's, for all of its attributes
	process_modules_(Ms, Var, Val, SoFar, MoreGoals),
	process_vars_(Vars, MoreGoals, Goals).

atts_modules_([], []).
atts_modules_([M:_|Atts], [M|Ms]) :-
	atts_modules_(Atts, Ms).

process_modules_([], _, _, Goals, Goals).
process_modules_([M|Ms], Var, Val, SoFar, Goals) :-
	M:verify_attributes(Var, Val, NewGoals0),
	modularize(NewGoals0, M, NewGoals),
	append(SoFar, NewGoals, MoreGoals),
	process_modules_(Ms, Var, Val, MoreGoals, Goals).

% Goals run in the order verify_attributes/3 returned them, so build the
% list head-first: the accumulator this used to prepend to reversed it.

modularize([], _, []).
modularize([H|T], M, [M:H|Goals]) :-
	modularize(T, M, Goals).

term_attvars_([], VsIn, VsIn).
term_attvars_([H|T], VsIn, VsOut) :-
	(	'$attributed_var'(H) ->
		term_attvars_(T, [H|VsIn], VsOut)
	;	term_attvars_(T, VsIn, VsOut)
	).

term_attributed_variables_(Term, Vs) :-
	can_be(Vs, list, term_attributed_variables_/2, _),
	term_variables(Term, Vs0),
	term_attvars_(Vs0, [], Vs).

:- help(call_residue_vars(@goal,-list), [iso(false)]).
:- meta_predicate(call_residue_vars(0,?)).

call_residue_vars(G, Ls) :-
	'$mark_start'(Mark),
	G,
	'$list_attributed'(Mark, Ls0),
	sort(Ls0, Ls).

% The goals come from Term's own variables, and then all is copied: a copy's attributes lose those of the variables within
% them, as of the one clpb keeps its formula on. In findall/3 throughout, so that a loop holds no frames.

copy_term(Term, Copy, Gs) :-
	findall(Term-Gs0, once((term_attributed_variables_(Term, Vs), collect_goals_(Vs, [], Gs0))), [Copy-Gs]).

collect_goals_([], GsIn, GsIn).
collect_goals_([V|T], GsIn, GsOut) :-
	'$attributes'(V, Atts),						% [] if another variable's goals took them all
	collect_goals_(Atts, V, GsIn, Gs),
	collect_goals_(T, Gs, GsOut).

% Once for each module, as attribute_goals//1 gives the goals for all of its attributes.

collect_goals_([], _, GsIn, GsIn).
collect_goals_([M:A|Atts], V, GsIn, GsOut) :-
	other_atts_(Atts, M, Atts1, As),
	(	catch(M:attribute_goals(V, Goals0, []), _, put_goals_([A|As], M, V, [], Goals0)) ->
		append(Goals0, GsIn, Gs)
	;	Gs = GsIn
	),
	collect_goals_(Atts1, V, Gs, GsOut).

other_atts_([], _, [], []).
other_atts_([M0:A|Atts], M, Others, As) :-
	(	M0 == M ->
		As = [A|As1], Others = Others1
	;	As = As1, Others = [M0:A|Others1]
	),
	other_atts_(Atts, M, Others1, As1).

% With none, those that put them back, the oldest first.

put_goals_([], _, _, Goals, Goals).
put_goals_([A|As], M, V, Goals0, Goals) :-
	put_goals_(As, M, V, [M:put_atts(V, A)|Goals0], Goals).

flatten(List, FlatList) :-
	flatten_(List, [], FlatList0),
	!,
	FlatList = FlatList0.

flatten_(Var, Tl, [Var|Tl]) :-
	var(Var),
	!.
flatten_([], Tl, Tl) :- !.
flatten_([Hd|Tl], Tail, List) :-
	!,
	flatten_(Hd, FlatHeadTail, List),
	flatten_(Tl, Tail, FlatHeadTail).
flatten_(NonList, Tl, [NonList|Tl]).

:- help(flatten(?list,?list), [iso(false), desc('Does as it says.')]).

% Debugging...

print_goals_(_, []).
print_goals_(Any, [Goal|Goals]) :-
	(Any -> write(',\n   ') ; true),
	write(Goal),
	(Goals == [] -> true ;	write(', ')),
	print_goals_(false, Goals).

dump_attvars_([], []).
dump_attvars_(Vars, Gs) :-
	collect_goals_(Vars, [], Gs).

% The toplevel's view of an undefined answer: library(tabling) prints it.

'$tbl_dump_delays'(Stage) :-
	catch(tabling:dump_delays_(Stage), _, true),
	!.
'$tbl_dump_delays'(_).

% Goals in the order they would run, as SWI prints them: collect_goals_/3 puts the last variable's first.

dump_attvars_(Any) :-
	'$list_attributed'(0, Vs0),
	sort(Vs0, Vs1),
	reverse(Vs1, Vs),
	dump_attvars_(Vs, Gs0),
	maplist(shown_goal_, Gs0, Gs),
	print_goals_(Any, Gs).

% A goal that one is to run later, as freeze/2 does, is shown without its user:, as SWI shows it.

shown_goal_(M:G0, M:G) :-
	catch(predicate_property(M:G0, meta_predicate(Spec)), _, fail),
	!,
	G0 =.. [F|As0],
	Spec =.. [_|Ss],
	maplist(shown_arg_, Ss, As0, As),
	G =.. [F|As].
shown_goal_(G, G).

shown_arg_(0, A0, A) :- nonvar(A0), A0 = user:A, !.
shown_arg_(_, A, A).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
%

:- meta_predicate(bagof(-,0,?)).
:- help(bagof(+term,:callable,?list), [iso(true)]).

/**
 * bagof(T, X1^…^Xn^G, L): [ISO 8.10.2]
 * The predicate determines all the solutions to the goal G,
 * whereby collecting copies of the template T and the
 * witness. The predicate then repeatedly succeeds for
 * the witness and the list of associated templates.
 */
% bagof(+Term, +Goal, -List)
bagof(T, G0, L) :-
	(var(L) -> true; must_be(L, list_or_partial_list, bagof/3, _)),
	% The meta-call hands over M:(V^G): free variables come from V^G, the rest is called in M.
	(	nonvar(G0), G0 = M:G, atom(M) -> H = M:H0 ; G = G0, H = H0 ),
	'$free_variable_set'(T^G, H0, W),
	(	W == []
	->	findall(T, H, L),
		L \== []
	;	findall(W-[+T], H, J),
		sys_same_vars_(J, _),
		keysort(J, K),
		sys_enum_runs_(K, W, L)
	).

:- meta_predicate(setof(-,0,?)).
:- help(setof(+term,+callable,?list), [iso(true)]).

/**
 * setof(T, X1^…^Xn^G, L): [ISO 8.10.3]
 * The predicate determines all the solutions to the goal G,
 * whereby collecting copies of the template T and the
 * witness. The predicate then repeatedly succeeds for
 * the witness and the set of associated templates.
 */
% setof(+Term, +Goal, -List)
setof(T, G0, L) :-
	(var(L) -> true; must_be(L, list_or_partial_list, setof/3, _)),
	% The meta-call hands over M:(V^G): free variables come from V^G, the rest is called in M.
	(	nonvar(G0), G0 = M:G, atom(M) -> H = M:H0 ; G = G0, H = H0 ),
	'$free_variable_set'(T^G, H0, W),
	(	W == []
	->	findall(T, H, L0),
		L0 \== [],
		sort(L0, L)
	;	findall(W-[+T], H, J),
		sys_same_vars_(J, _),
		sort(J, K),
		sys_enum_runs_(K, W, L)
	).

% sys_same_vars_(+Pairs, +List)
sys_same_vars_([K-_|L], V) :-
	term_variables(K, V, _),
	sys_same_vars_(L, V).
sys_same_vars_([], _).

% sys_enum_runs_(+Pairs, +Term, -List)
% The last run is decided before K = W, which can wake a hook whose choices a cut after it would drop.
sys_enum_runs_([K-[+V]|L], W, Q) :-
	sys_key_run_(L, K, R, H),
	(H == [] -> K = W, Q = [V|R]; K = W, Q = [V|R]; sys_enum_runs_(H, W, Q)).

% sys_key_run_(+Pairs, +Term, -List, -Pairs)
sys_key_run_([K-[+V]|L], J, [V|R], H) :- K == J, !,
	sys_key_run_(L, J, R, H).
sys_key_run_(L, _, [], L).

%
%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% Edinburgh...

:- help(get0(?integer), [iso(false),deprecated(true)]).
:- help(get0(+stream,?integer), [iso(false),deprecated(true)]).
:- help(get0(+term), [iso(false),deprecated(true)]).
:- help(get0(+stream,+term), [iso(false),deprecated(true)]).
:- help(put(+integer), [iso(false),deprecated(true)]).
:- help(put(+stream,+integer), [iso(false),deprecated(true)]).
:- help(see(+filename), [iso(false),deprecated(true)]).
:- help(tell(+filename), [iso(false),deprecated(true)]).
:- help(append(+filename), [iso(false),deprecated(true)]).

get0(C) :- get_code(C).
get0(S, C) :- get_code(S, C).
display(T) :- write_canonical(T).
display(S, T) :- write_canonical(S, T).
put(C) :- put_code(C).
put(S,C) :- put_code(S, C).
see(F) :- '$edin_stream'(F, input, read, see/1, S), set_input(S).
tell(F) :- '$edin_stream'(F, output, write, tell/1, S), set_output(S).
append(F) :- '$edin_stream'(F, output, append, append/1, S), set_output(S).

% user, a stream or alias, or a file see/tell/append opened and has not closed, else open it, as in SWI.
% Its files are kept in user:, where this file is, whatever the caller's context module.

:- dynamic('$edin_file'/3).

'$edin_stream'(F, _, _, PI, _) :- var(F), !, throw(error(instantiation_error, PI)).
'$edin_stream'(user, input, _, _, user_input) :- !.
'$edin_stream'(user, output, _, _, user_output) :- !.
'$edin_stream'(S, _, _, _, S) :- is_stream(S), !.
'$edin_stream'(F, Dir, _, _, S) :-
	atom(F),
	absolute_file_name(F, Abs),
	user:'$edin_file'(S0, Abs, Dir),
	(	is_stream(S0), stream_property(S0, file_name(F0)), absolute_file_name(F0, Abs)
	->	!, S = S0
	;	retract(user:'$edin_file'(S0, Abs, Dir)), fail
	).
'$edin_stream'(F, Dir, Mode, _, S) :-
	open(F, Mode, S),
	(	atom(F)
	->	absolute_file_name(F, Abs), assertz(user:'$edin_file'(S, Abs, Dir))
	;	true
	).

%
%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%

% The recorded database, as in SWI. A key is an atom, an integer, or a compound
% that counts only by name and arity. Each record is a clause of '$record'/2, so
% its reference is a clause reference that erase/1 and instance/2 take. It is
% qualified with user:, where this file is, so lists:recorda/2 records there too.

% Legacy assert/1, as assertz/1, which SWI still has (LPTP's SWI adapter uses it); qualified with the caller's module.

:- meta_predicate(assert(:)).

assert(C) :- assertz(C).

:- help(assert(+term), [iso(false)]).

:- help(recorda(+term,?term), [iso(false)]).
:- help(recorda(+term,?term,-term), [iso(false)]).
:- help(recordz(+term,?term), [iso(false)]).
:- help(recordz(+term,?term,-term), [iso(false)]).
:- help(recorded(?term,?term), [iso(false)]).
:- help(recorded(?term,?term,?term), [iso(false)]).
:- help(current_key(?term), [iso(false)]).
:- help(instance(+term,?term), [iso(false)]).

:- dynamic('$record'/2).

recorda(K, V) :- '$record_id'(K, Id, recorda/2), asserta(user:'$record'(Id, V)).
recorda(K, V, R) :- '$record_ref'(R, recorda/3), '$record_id'(K, Id, recorda/3), asserta(user:'$record'(Id, V), R).
recordz(K, V) :- '$record_id'(K, Id, recordz/2), assertz(user:'$record'(Id, V)).
recordz(K, V, R) :- '$record_ref'(R, recordz/3), '$record_id'(K, Id, recordz/3), assertz(user:'$record'(Id, V), R).
recorded(K, V) :- var(K), !, '$record_ids'(Ids), member(Id, Ids), '$record_key'(Id, K), user:'$record'(Id, V).
recorded(K, V) :- '$record_id'(K, Id, recorded/2), user:'$record'(Id, V).
recorded(K, V, R) :- '$recorded'(K, V, R, recorded/3).

current_key(K) :- '$record_ids'(Ids), member(Id, Ids), '$record_key'(Id, K).

instance(R, _) :- var(R), !, throw(error(instantiation_error, instance/2)).
instance(R, T) :-
	clause(H, B, R),
	(	H = '$record'(_, V), B == true
	->	T = V
	;	T = (H :- B)
	).

'$recorded'(K, V, R, _) :- nonvar(R), !, clause(user:'$record'(Id, V), true, R), '$record_key'(Id, K).
'$recorded'(K, V, R, _) :- var(K), !, '$record_ids'(Ids), member(Id, Ids), '$record_key'(Id, K), clause(user:'$record'(Id, V), true, R).
'$recorded'(K, V, R, PI) :- '$record_id'(K, Id, PI), clause(user:'$record'(Id, V), true, R).

'$record_id'(K, _, PI) :- var(K), !, throw(error(instantiation_error, PI)).
'$record_id'(K, K, _) :- atom(K), !.
'$record_id'(K, K, _) :- integer(K), !.
'$record_id'(K, '$key'(N, A), _) :- compound(K), !, functor(K, N, A).
'$record_id'(K, _, PI) :- throw(error(type_error(key, K), PI)).

'$record_key'('$key'(N, A), K) :- !, functor(K, N, A).
'$record_key'(K, K).

'$record_ref'(R, PI) :- nonvar(R), !, throw(error(uninstantiation_error(R), PI)).
'$record_ref'(_, _).

'$record_ids'(Ids) :- findall(Id, clause(user:'$record'(Id, _), true), L), sort(L, Ids).

%
%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%

% A minimal print_message/2, worded as SWI's: format(F, A) and ISO error terms to
% user_error, informational ones only when verbose. No message_hook/3 or
% prolog:message//1.

:- help(print_message(+atom,+term), [iso(false)]).

print_message(Kind, _) :- var(Kind), !, throw(error(instantiation_error, print_message/2)).
print_message(silent, _) :- !.
print_message(informational, _) :- current_prolog_flag(verbose, false), !.
print_message(Kind, Msg) :-
	'$message_prefix'(Kind, Prefix),
	(	catch('$message_text'(Msg, Text), _, fail)
	->	true
	;	format(atom(Text), "Unknown message: ~q", [Msg])
	),
	format(user_error, "~w~w~n", [Prefix, Text]).

'$message_prefix'(error, 'ERROR: ') :- !.
'$message_prefix'(warning, 'Warning: ') :- !.
'$message_prefix'(informational, '% ') :- !.
'$message_prefix'(_, '').

'$message_text'(format(F, A), Text) :- !, format(atom(Text), F, A).
'$message_text'(error(E, Ctx), Text) :-
	(	'$error_text'(E, T0) -> true ; format(atom(T0), "Unknown error term: ~q", [E]) ),
	(	nonvar(Ctx), Ctx = context(PI, Extra) -> true ; PI = Ctx, Extra = _ ),
	(	nonvar(PI), PI = _/_, E \== existence_error(procedure, PI) -> format(atom(T1), "~q: ~w", [PI, T0]) ; T1 = T0 ),
	(	atom(Extra) -> format(atom(Text), "~w (~w)", [T1, Extra]) ; Text = T1 ).

'$error_text'(instantiation_error, 'Arguments are not sufficiently instantiated').
'$error_text'(uninstantiation_error(C), T) :- format(atom(T), "Uninstantiated argument expected, found ~q", [C]).
'$error_text'(type_error(Type, V), T) :- '$error_kind'(V, K), format(atom(T), "Type error: `~w' expected, found `~q' (~w)", [Type, V, K]).
'$error_text'(domain_error(D, V), T) :- format(atom(T), "Domain error: `~w' expected, found `~q'", [D, V]).
'$error_text'(existence_error(procedure, PI), T) :- !, format(atom(T), "Unknown procedure: ~q", [PI]).
'$error_text'(existence_error(Type, V), T) :- format(atom(T), "~w `~q' does not exist", [Type, V]).
'$error_text'(permission_error(A, Type, C), T) :-
	atomic_list_concat(Ws, '_', Type), atomic_list_concat(Ws, ' ', Type1),
	(	sub_atom(Type, _, _, 0, procedure)
	->	format(atom(T), "No permission to ~w ~w ~q", [A, Type1, C])
	;	format(atom(T), "No permission to ~w ~w `~q'", [A, Type1, C])
	).
'$error_text'(representation_error(R), T) :- format(atom(T), "Cannot represent due to `~w'", [R]).
'$error_text'(evaluation_error(E), T) :- format(atom(T), "Arithmetic: evaluation error: `~w'", [E]).
'$error_text'(resource_error(R), T) :- format(atom(T), "Not enough resources: ~w", [R]).
'$error_text'(syntax_error(S), T) :-
	(	atom(S), S \== ''
	->	atomic_list_concat(Ws, '_', S), atomic_list_concat(Ws, ' ', S1),
		sub_atom(S1, 0, 1, _, C), atom_upper(C, U), sub_atom(S1, 1, _, 0, Rest), atom_concat(U, Rest, S2)
	;	S2 = S
	),
	format(atom(T), "Syntax error: ~w", [S2]).

'$error_kind'(V, 'a var') :- var(V), !.
'$error_kind'(V, 'an integer') :- integer(V), !.
'$error_kind'(V, 'a float') :- float(V), !.
'$error_kind'(V, 'an atom') :- atom(V), !.
'$error_kind'(V, 'a string') :- '$string'(V), !.
'$error_kind'(V, 'a list') :- is_list(V), !.
'$error_kind'(_, 'a compound').

%
%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%

% atom_string/2, upcase_atom/2 and downcase_atom/2 as in SWI: any text in, and a
% bound second argument compared as text.

:- help(atom_string(?atomic,?term), [iso(false)]).
:- help(upcase_atom(+term,?term), [iso(false)]).
:- help(downcase_atom(+term,?term), [iso(false)]).

% The empty string is [], so a second argument of [] is the empty text.

atom_string(A, S) :-
	(	var(A)
	->	(	var(S) -> throw(error(instantiation_error, atom_string/2)) ; true ),
		'$string_atom'(S, A)
	;	(	atomic(A) -> true ; throw(error(type_error(atom, A), atom_string/2)) ),
		'$text_atom'(A, T, atom_string/2),
		(	var(S) -> format(string(S), "~w", [T]) ; '$string_atom'(S, T) )
	).

'$string_atom'(S, A) :- S == [], !, A = ''.
'$string_atom'(S, A) :- '$text_atom'(S, A, atom_string/2).

% SWI's string_chars/2, string_code/3, string_to_atom/2, number_string/2 and term_string/2,3. A string is a packed
% list of characters here, so string_chars/2 mostly packs or unpacks.

:- help(string_chars(?string,?list), [iso(false)]).
:- help(string_code(?integer,+string,?integer), [iso(false)]).
:- help(string_to_atom(?string,?atom), [iso(false)]).
:- help(number_string(?number,?string), [iso(false)]).
:- help(term_string(?term,?string), [iso(false)]).
:- help(term_string(?term,?string,+list), [iso(false)]).

string_chars(S, Cs) :-
	(	var(S)
	->	'$text_list'(Cs, string_chars/2),
		format(string(S), "~s", [Cs])
	;	'$text_chars'(S, Cs0, string_chars/2),
		Cs = Cs0
	).

string_code(I, S, C) :-
	(	var(S) -> throw(error(instantiation_error, string_code/3))
	;	number(S) -> throw(error(type_error(string, S), string_code/3))
	;	true
	),
	(	var(I) -> true
	;	\+ integer(I) -> throw(error(type_error(integer, I), string_code/3))
	;	I < 0 -> throw(error(domain_error(not_less_than_zero, I), string_code/3))
	;	true
	),
	'$text_chars'(S, Cs, string_code/3),
	nth1(I, Cs, Ch),
	char_code(Ch, C).

string_to_atom(S, A) :- atom_string(A, S).

% Fails, as SWI's does, on text that isn't a number, leading layout and overflow included; the string must be text, not an atom.

number_string(N, S) :-
	(	var(S)
	->	(	var(N) -> throw(error(instantiation_error, number_string/2))
		;	number(N) -> format(string(S), "~w", [N])
		;	throw(error(type_error(number, N), number_string/2))
		)
	;	(	(number(S) ; atom(S), S \== []) -> throw(error(type_error(string, S), number_string/2)) ; true ),
		(	nonvar(N), \+ number(N) -> throw(error(type_error(number, N), number_string/2)) ; true ),
		'$text_chars'(S, Cs0, number_string/2),
		(	Cs0 = ['+', D|Cs1], D @>= '0', D @=< '9' -> Cs = [D|Cs1] ; Cs = Cs0 ),
		Cs = [C0|Cs2],
		char_code(C0, Code0), Code0 > 32,
		(	Code0 =:= 0'-, Cs2 = [C1|_] -> char_code(C1, Code1), Code1 > 32 ; true ),
		catch(number_chars(N0, Cs), error(E, Ctx), ((E = syntax_error(_) ; E = representation_error(_)) -> fail ; throw(error(E, Ctx)))),
		N = N0
	).

term_string(T, S) :- term_string(T, S, []).

% Reads given text, any kind, or writes the term quoted unless the options say otherwise, as SWI's does.

term_string(T, S, Opts) :-
	(	S == []
	->	read_term_from_atom('', T, Opts)
	;	(atom(S) ; '$string'(S))
	->	read_term_from_atom(S, T, Opts)
	;	nonvar(S)
	->	'$text_chars'(S, Cs, term_string/3),
		format(string(S1), "~s", [Cs]),
		read_term_from_atom(S1, T, Opts)
	;	(	memberchk(quoted(_), Opts) -> Opts1 = Opts ; Opts1 = [quoted(true)|Opts] ),
		format(string(S), "~W", [T, Opts1])
	).

% Text as a list of characters: [] is the empty string, a string is already one unless packed codes, and a number is written out.

'$text_chars'(T, Cs, _) :- T == [], !, Cs = [].
'$text_chars'(T, Cs, _) :- '$string'(T), !, ( T = [C|_], integer(C) -> format(chars(Cs), "~s", [T]) ; Cs = T ).
'$text_chars'(T, Cs, _) :- atom(T), !, atom_chars(T, Cs).
'$text_chars'(T, Cs, _) :- number(T), !, number_chars(T, Cs).
'$text_chars'([C|Cs0], Cs, PI) :- !, '$text_list'([C|Cs0], PI), format(chars(Cs), "~s", [[C|Cs0]]).
'$text_chars'(T, _, PI) :- throw(error(type_error(string, T), PI)).

% A proper list of characters or codes, or the error SWI gives.

'$text_list'(L, PI) :- var(L), !, throw(error(instantiation_error, PI)).
'$text_list'(L, _) :- '$string'(L), !.
'$text_list'([], _) :- !.
'$text_list'([C|Cs], PI) :- !, '$text_element'(C, PI), '$text_list'(Cs, PI).
'$text_list'(L, PI) :- throw(error(type_error(list, L), PI)).

'$text_element'(C, PI) :- var(C), !, throw(error(instantiation_error, PI)).
'$text_element'(C, _) :- atom(C), atom_length(C, 1), !.
'$text_element'(C, _) :- integer(C), C >= 0, C =< 0x10FFFF, !.
'$text_element'(C, PI) :- throw(error(type_error(character, C), PI)).

upcase_atom(T, U) :- '$case_atom'(T, U, atom_upper, upcase_atom/2).
downcase_atom(T, U) :- '$case_atom'(T, U, atom_lower, downcase_atom/2).

'$case_atom'(T, _, _, PI) :- var(T), !, throw(error(instantiation_error, PI)).
'$case_atom'(T, U, Conv, PI) :-
	(	(atom(T) ; number(T)) -> '$text_atom'(T, A, PI)
	;	'$list_text'(T, A) -> true
	;	throw(error(type_error(string, T), PI))
	),
	call(Conv, A, C),
	(	var(U) -> U = C ; '$text_atom'(U, C, PI) ).

% The text of an atom, number, string, or code or char list, as an atom.

'$text_atom'(T, A, _) :- atom(T), !, A = T.
'$text_atom'(T, A, _) :- number(T), !, format(atom(A), "~w", [T]).
'$text_atom'(T, A, _) :- '$string'(T), !, atom_chars(A, T).
'$text_atom'([C|Cs], A, _) :- atom(C), !, atom_chars(A, [C|Cs]).
'$text_atom'([C|Cs], A, _) :- integer(C), !, atom_codes(A, [C|Cs]).
'$text_atom'(T, _, PI) :- throw(error(type_error(string, T), PI)).

% must_be(atom, T) for a file, path or host name, which SWI takes as any text: A is T as an atom.

'$must_be_text'(T, A) :-
	(	nonvar(T), ('$string'(T) ; T = [_|_]), catch('$text_atom'(T, A0, _), _, fail)
	->	A = A0
	;	must_be(atom, T), A = T
	).

%
%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%

% The writer offers each nonvar subterm here under portray(true); an error in portray/1 is a refusal

'$portray_hook'(T) :-
	catch(portray(T), _, fail), !.

:- help(print(+term), [iso(false)]).
:- help(print(+stream,+term), [iso(false)]).

print(T) :- current_output(S), format(S, "~p", [T]).
print(S, T) :- format(S, "~p", [T]).

:- help(open(+atom,+atom,--stream), [iso(true)]).

open(F, M, S) :- open(F, M, S, []).

:- meta_predicate(engine_create(?,0,?)).
:- meta_predicate(engine_create(?,0,?,?)).

engine_create(T, G, S) :- '$engine_create'(T, G, S, []).
engine_create(T, G, S, L) :- '$engine_create'(T, G, S, L).

:- help(engine_create(+term,+callable,?stream), [iso(false)]).
:- help(engine_create(+term,+callable,?stream,+list), [iso(false)]).

engine_post(E, T, R) :-
	engine_post(E, T),
	engine_next(E, R).

current_engine(E) :-
	stream_property(E, engine(true)).

:- help(chars_base64(+atom,?atom,+list), [iso(false)]).

chars_base64(Plain, Base64, Opts) :- base64(Plain, Base64, Opts).

:- help(chars_urlenc(+atom,?atom,+list), [iso(false)]).

chars_urlenc(Plain, Url, Opts) :- urlenc(Plain, Url, Opts).

:- help(term_to_atom(?term,?atom), [iso(false)]).

% Writes quoted so the atom reads back as the same term, and reads when the atom is given.

term_to_atom(T, A) :-
	(	var(A)
	->	write_term_to_atom(A, T, [quoted(true)])
	;	read_term_from_atom(A, T, [])
	).

:- help(absolute_filename(+atom,?atom), [iso(false)]).

absolute_file_name(R, A) :- absolute_file_name(R, A, []).

:- help('$client'(+atom,-atom,-atom,--stream), [iso(false)]).

'$client'(Url, S) :- '$client'(Url, _, _, S, []).

:- help('$client'(+atom,-atom,-atom,--stream), [iso(false)]).

'$client'(Url, Host, Path, S) :- '$client'(Url, Host, Path, S, []).

:- help('$server'(+atom,--stream), [iso(false)]).

'$server'(Host, S) :- '$server'(Host, S, []).

:- help(load_files(+list), [iso(false)]).

load_files(Files) :- load_files(Files,[]).

:- help(load_files(+list), [iso(false)]).

consult(Files) :- load_files(Files,[]).

:- help(reconsult(+list), [iso(false),deprecated(true)]).

reconsult(Files) :- load_files(Files,[]).

:- help(deconsult(+list), [iso(false),deprecated(true)]).

deconsult(Files) :- unload_files(Files).

:- help('?='(+term,+term), [iso(false)]).

?=(X, Y) :- \+ unifiable(X, Y, [_|_]).

:- help(atom_number(?atom,?number), [iso(false)]).

atom_number(A, N) :-
	atom(A),
	!,
	atom_codes(A, Codes),
	'$number_start'(Codes),
	catch(number_codes(N, Codes), error(syntax_error(_),_), fail).
atom_number(A, N) :-
	number(N),
	number_codes(N,Codes), atom_codes(A, Codes).


'$skip_list'(Skip, Xs0, Xs) :- '$skip_max_list'(Skip,_, Xs0, Xs).

:- help(term_hash(+term,+list,-integer), [iso(false)]).

term_hash(Term, _Opts, Hash) :- term_hash(Term, Hash).

read_term_from_chars_(T, Cs, Rest) :-
	'$read_term_from_chars'(T, [], Cs, Rest).

read_term_from_chars_(T, Opts, Cs, Rest) :-
	'$read_term_from_chars'(T, Opts, Cs, Rest).

:- help(read_from_atom(+atom,?term), [iso(false)]).

read_from_atom(A, T) :- read_term_from_atom(A, T, []).

% Sinks as format/3 takes them: a variable or anything else is an error, not a silent failure, and a bound one is compared.

with_output_to(S, _) :-
	\+ '$output_sink'(S), !,
	(	var(S) -> throw(error(instantiation_error, with_output_to/2))
	;	throw(error(type_error(structure, S), with_output_to/2))
	).

with_output_to(chars(Cs, T), Goal) :- !,
	setup_call_cleanup(
		'$capture_output',
		once(Goal),
		'$capture_output_to_chars'(Chs)
	), !,
	format(chars(Cs, T), "~s", [Chs]).

with_output_to(codes(Cs, T), Goal) :- !,
	setup_call_cleanup(
		'$capture_output',
		once(Goal),
		'$capture_output_to_chars'(Chs)
	), !,
	format(codes(Cs, T), "~s", [Chs]).

with_output_to(chars(Cs), Goal) :-
	setup_call_cleanup(
		'$capture_output',
		once(Goal),
		'$capture_output_to_chars'(Cs0)
	), !,
	Cs = Cs0.

with_output_to(string(Cs), Goal) :-
	setup_call_cleanup(
		'$capture_output',
		once(Goal),
		'$capture_output_to_chars'(Cs0)
	), !,
	Cs = Cs0.

with_output_to(codes(Cs), Goal) :-
	setup_call_cleanup(
		'$capture_output',
		once(Goal),
		'$capture_output_to_chars'(Chs)
	), !,
	string_codes(Chs, Cs0),
	Cs = Cs0.

with_output_to(atom(Cs), Goal) :-
	setup_call_cleanup(
		'$capture_output',
		once(Goal),
		'$capture_output_to_atom'(Cs0)
	), !,
	Cs = Cs0.

'$output_sink'(S) :- var(S), !, fail.
'$output_sink'(atom(_)).
'$output_sink'(string(_)).
'$output_sink'(chars(_)).
'$output_sink'(codes(_)).
'$output_sink'(chars(_, _)).
'$output_sink'(codes(_, _)).

:- help(numbervars(+term,+integer,?integer), [iso(false)]).

numbervars(Term, N0, N) :-
   must_be(N0, integer, numbervars/3, _),
   can_be(N, integer, numbervars/3, _),
   term_variables(Term, Vars),
   numberlist_(Vars, N0, N).

numberlist_([], N, N).
numberlist_(['$VAR'(N0)|Vars], N0, N) :-
   N1 is N0+1,
   numberlist_(Vars, N1, N).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
%

thread_property(P) :-
	thread_self(Id),
	thread_property(Id, P).

:- meta_predicate(with_mutex(-,0)).

with_mutex(Id, Goal) :-
	setup_call_cleanup(mutex_lock(Id), once(Goal), mutex_unlock(Id)).

:- meta_predicate(thread_create(0,-)).

thread_create(Goal, Id) :-
	thread_create(Goal, Id, []).

thread_join(Id) :-
	thread_join(Id, _).

thread_send_message(Term) :-
	thread_self(Id),
	thread_send_message(Id, Term).

thread_get_message(Term) :-
	thread_self(Id),
	thread_get_message(Id, Term).

thread_peek_message(Term) :-
	thread_self(Id),
	thread_peek_message(Id, Term).

xthread_statistics(K, V) :-
	thread_self(Id),
	thread_statistics(Id, K, V).

message_queue_create(Id) :-
	message_queue_create(Id, []).

mutex_create(Id) :-
	mutex_create(Id, []).

%
%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%

% NOTE: this doesn't display var names properly...

:- help(pretty(+predicateindicator), [iso(false)]).

pretty(PI) :-
	nonvar(PI),
	(   PI = Name/Arity0 ->
		Arity = Arity0
	;   PI = Name//Arity0 ->
		Arity is Arity0 + 2
	;   type_error(predicate_indicator, PI, listing/1)
	),
	functor(Head, Name, Arity),
	\+ \+ clause(Head, _), % only true if there is at least one clause
	(   clause(Head, Body),
		(   Body == true ->
			portray_clause(Head)
		;   portray_clause((Head :- Body))
		),
		false
	;   true
	).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
%

:- help(current_op(?integer,?atom,?atom), [iso(true)]).

current_op(A, B, C) :- var(A), var(B), var(C),
	!,
	'$current_ops'(Ops),
	member(op(A, B, C), Ops).
current_op(_, _, C) :- nonvar(C), \+ atom(C),
	!, throw(error(type_error(atom,C), current_op/3)).
current_op(_, B, _) :- nonvar(B), \+ atom(B),
	!, throw(error(domain_error(operator_specifier, B), current_op/3)).
current_op(_, B, _) :- nonvar(B),
	\+ memberchk(B,[xf, yf, fx, fy, xfx, xfy, yfx]),
	!, throw(error(domain_error(operator_specifier, B), current_op/3)).
current_op(A, _, _) :- nonvar(A),
	\+ integer(A),
	!, throw(error(domain_error(operator_priority, A), current_op/3)).
current_op(A, _, _) :- nonvar(A),
	\+ (A >= 0),
	!, throw(error(domain_error(operator_priority, A), current_op/3)).
current_op(A, _, _) :- nonvar(A),
	\+ (A =< 1200),
	!, throw(error(domain_error(operator_priority, A), current_op/3)).
current_op(A, B, C) :-
	(	atom(C) -> '$current_ops'(C, Ops)	% only that name's
	;	'$current_ops'(Ops)
	),
	member(op(A, B, C), Ops).

%
%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
%

:- help(sre_match_all_in_file(+pattern,+filename,-list), [iso(false)]).

sre_match_all_in_file(Pat, Filename, L) :-
	setup_call_cleanup(
		open(Filename, read, S, [mmap(Cs)]),
		sre_match_all(Pat, Cs, L),
		close(S)
	).

:- help(sre_match_all(+pattern,+text,-list), [iso(false)]).

sre_match_all(Pat, Text, L) :-
	sre_compile(Pat, Reg),
	sre_match_all_(Reg, Text, [], L2),
	reverse(L2, L).

sre_match_all_(_, [], L, L) :- !.
sre_match_all_(Reg, TextIn, L0, L) :-
	sre_matchp(Reg, TextIn, Match, TextOut),
	(	Match \= [] ->		% [] for no match or an empty one, which would loop
		sre_match_all_(Reg, TextOut, [Match|L0], L)
	;	L = L0
	).

:- help(sre_match_all_pos_in_file(+pattern,+filename,-list), [iso(false)]).

sre_match_all_pos_in_file(Pat, Filename, L) :-
	setup_call_cleanup(
		open(Filename, read, S, [mmap(Cs)]),
		sre_match_all_pos(Pat, Cs, L),
		close(S)
	).

:- help(sre_match_all_pos(+pattern,+subst,-list), [iso(false)]).

sre_match_all_pos(Pat, Text, L) :-
	sre_compile(Pat, Reg),
	sre_match_all_pos_(Reg, Text, 0, [], L2),
	reverse(L2, L).

sre_match_all_pos_(_, [], _, L, L) :- !.
sre_match_all_pos_(Reg, TextIn, Offset, L0, L) :-
	sre_matchp(Reg, TextIn, Match, TextOut),
	(	Match \= [] ->
		string_length(TextIn, N0),
		string_length(Match, N1),
		string_length(TextOut, N2),
		Pos is N0 - (N1 + N2) + Offset,
		Pos2 is Pos + N1,
		sre_match_all_pos_(Reg, TextOut, Pos2, [Pos-N1|L0], L)
	;	L = L0
	).

:- help(sre_subst_all_in_file(+pattern,+filename,+subst,-list), [iso(false)]).

sre_subst_all_in_file(Pat, Filename, Subst, L) :-
	setup_call_cleanup(
		open(Filename, read, S, [mmap(Cs)]),
		sre_subst_all(Pat, Cs, Subst, L),
		close(S)
	).

:- help(sre_subst_all(+pattern,+text,+subst,-text), [iso(false)]).

sre_subst_all(Pat, Text, Subst, L) :-
	sre_compile(Pat, Reg),
	sre_subst_all_(Reg, Text, Subst, [], L0),
	reverse(L0, L1),
	append(L1, L).

sre_subst_all_(_, [], _, L, L) :- !.
sre_subst_all_(Reg, TextIn, Subst, L0, L) :-
	sre_matchp(Reg, TextIn, Match, _),
	sre_substp(Reg, TextIn, Prefix, TextOut),
	(	Match \= [] ->
		sre_subst_all_(Reg, TextOut, Subst, [Subst,Prefix|L0], L)
	;	L = [Prefix|L0]
	).

%
%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%

% SWI-compatible library(option)

option(Opt, Options, _Default) :-
	memberchk(Opt, Options), !.
option(Opt, _, Default) :-
	functor(Opt, _, 1),
	arg(1, Opt, Default).

option(Opt, Options) :-
	memberchk(Opt, Options).

process_wait(Pid, Status, Opts) :-
	'$process_wait'(Pid, Status, Opts).

:- help(process_wait(+integer,-term,?list), [iso(false)]).

process_wait(Pid, Status) :-
	'$process_wait'(Pid, Status, []).

:- help(process_wait(+integer,-term), [iso(false)]).

thread_join(Tid, Status) :-
	'$thread_join'(Tid, Status).

:- help(thread_join(+thread,-term), [iso(false)]).

:- meta_predicate(sys_forall(0,0)).

sys_forall(Cond, Action) :-
	\+ (Cond, \+ Action).


% Keys as SWI-Prolog's library(ssl) loads them: an EC key on one of the three curves in full for ecdsa_sign/4 and
% ecdsa_verify/4, an RSA one as rsa(N, E, D, P, Q, DP, DQ, QI) for rsa_sign/4 and rsa_verify/4, a public one's last six
% parts -, an Ed25519 one as ed25519(Hex) for library(crypto), where the TLS library has them, and any other key as
% private_key(Kind) or public_key(Kind), Kind an atom such as dsa_key or ec_key.

:- if(predicate_property('$load_ec_key'(_,_,_,_,_,_,_,_), built_in)).

load_private_key(S, Password, Key) :-
	'$key_stream'(S, load_private_key/3),
	(	var(Password)
	->	throw(error(instantiation_error, load_private_key/3))
	;	atom(Password) -> true
	;	is_list(Password), (maplist(integer, Password) ; maplist(atom, Password)) -> true
	;	throw(error(type_error(string, password), load_private_key/3))
	),
	'$key_bytes'(S, Bytes),
	RSA = rsa(N, _, _, _, _, _, _, _),
	(	'$load_ec_key'(Bytes, Password, true, Kind, Curve, D, Q, RSA)
	->	(	nonvar(Curve)
		->	Key = private_key(ec(D, Q, Curve))
		;	nonvar(N)
		->	Key = private_key(RSA)
		;	Kind == ed25519, nonvar(D)
		->	Key = private_key(ed25519(D))
		;	atom_concat(Kind, '_key', K),
			Key = private_key(K)
		)
	;	throw(error(permission_error(read, key, S), load_private_key/3))
	).

:- help(load_private_key(+stream,+atom,-term), [iso(false)]).

load_public_key(S, Key) :-
	'$key_stream'(S, load_public_key/2),
	'$key_bytes'(S, Bytes),
	RSA = rsa(N, _, _, _, _, _, _, _),
	(	'$load_ec_key'(Bytes, '', false, Kind, Curve, _, Q, RSA)
	->	(	nonvar(Curve)
		->	Key = public_key(ec(-, Q, Curve))
		;	nonvar(N)
		->	Key = public_key(RSA)
		;	Kind == ed25519, nonvar(Q)
		->	Key = public_key(ed25519(Q))
		;	atom_concat(Kind, '_key', K),
			Key = public_key(K)
		)
	;	throw(error(permission_error(read, key, S), load_public_key/2))
	).

:- help(load_public_key(+stream,-term), [iso(false)]).

'$key_stream'(S, PI) :-
	(	var(S) -> throw(error(instantiation_error, PI))
	;	is_stream(S) -> true
	;	throw(error(existence_error(stream, S), PI))
	).

% The key's bytes, a text stream read as binary for the while, as PEM and DER are bytes.
'$key_bytes'(S, Bytes) :-
	(	stream_property(S, type(binary))
	->	'$key_bytes_'(S, Bytes)
	;	setup_call_cleanup(set_stream(S, type(binary)), '$key_bytes_'(S, Bytes), set_stream(S, type(text)))
	).

'$key_bytes_'(S, Bytes) :-
	get_byte(S, B),
	(	B =:= -1
	->	Bytes = []
	;	Bytes = [B|Bs],
		'$key_bytes_'(S, Bs)
	).

:- endif.

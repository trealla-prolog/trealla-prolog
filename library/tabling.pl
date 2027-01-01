% Tabling: the (:- table)/1 directive and its driver. Data structures
% (variant/answer tries, worklists, scheduling) are native - see the
% '$tbl_*' builtins in src/tabling.c; suspension uses reset/shift.
%
% The "tabling" prolog flag (default true) gates it at call time:
% when false, tabled predicates run as PLAIN calls - no memoization,
% no termination guarantees (left recursion loops again), which makes
% A/B comparison of a program with and without tabling a one-liner.
%
% Helpers precede the user:term_expansion clauses at the bottom, which
% become active the moment they load.

:- module(tabling, [start_tabling/2,
	abolish_all_tables/0, abolish_table/1, abolish_table_subgoals/1, current_table/2,
	incremental/1, (tnot)/1, call_delays/2, undefined/0,
	delays_residual_program/2, call_residual_program/2, answer_residual/2,
	op(1150, fx, table)]).

:- use_module(library(dcgs)).
:- use_module(library(lists)).

% A table is of the predicate called, so of the module that defines it,
% as in SWI. What names one here is looked up in the caller's module, as
% a call there would be, and found if that imports it or it is user's.
% The caller's module is '$tbl_caller'/1's, if nothing is called before it:
% a meta_predicate/1 gives none to a variable, nor to a goal from user.
%
% in_module(+Term0, +Caller, -M, -Term): Term0 without its qualification,
% as M:Term, or Caller:Term if it has none. M is unbound if it was.

in_module(T0, M0, M, T) :-
	(  nonvar(T0), T0 = M1:T1 ->
	   in_module(T1, M1, M, T)
	;  M = M0, T = T0
	).

% incremental(+Spec) - ":- incremental(q/1)" marks a DYNAMIC predicate
% as one whose assert/retract invalidates the tables that consulted it.
% `incremental` is not a known directive, so the loader runs it as an
% ordinary goal and this needs no parser support. SWI's
% ":- dynamic q/1 as incremental" and dynamic/2 are the parser's.
%
% Deliberately NOT a prefix operator, so the parens are required. At a
% priority loose enough for ":- incremental q/1" it could no longer
% appear as the right operand of `as` (xfx 700, max 699), which is
% exactly where ":- table p/1 as incremental" needs it - and it would
% make a common word an operator for every user of this library.
%
% Both halves must opt in: this one, and ":- table p/1 as incremental"
% on the table side. A table only collects dependencies if it is
% incremental, and only on predicates that are.

incremental(Spec0) :-
	'$tbl_caller'(M0),
	in_module(Spec0, M0, M, Spec),
	(  ( var(M) ; var(Spec) ) ->
	   throw(error(instantiation_error, incremental/1))
	;  incremental_(Spec, M)
	).

incremental_((A,B), M) :- !,
	incremental(M:A),
	incremental(M:B).
incremental_(Name//Arity, M) :-
	atom(Name), integer(Arity), Arity >= 0, !,
	Arity2 is Arity + 2,
	incremental_(Name/Arity2, M).
incremental_(Name/Arity, M) :-
	atom(Name), integer(Arity), Arity >= 0, !,
	'$tbl_set_pred_incremental'(M, Name, Arity).
incremental_(Spec, _) :-
	throw(error(type_error(predicate_indicator, Spec), incremental/1)).

abolish_all_tables :-
	'$tbl_abolish_all_tables'.

% abolish_table(+Spec) drops every table of ONE predicate, where Spec
% takes the same shapes as the (:- table) directive: Name/Arity,
% Name//Arity for a DCG non-terminal, or a comma-conjunction of those.
%
% A non-incremental table does not notice assert/retract, so this is how to invalidate one without abolishing every table.

abolish_table(Spec0) :-
	'$tbl_caller'(M0),
	in_module(Spec0, M0, M, Spec),
	(  ( var(M) ; var(Spec) ) ->
	   throw(error(instantiation_error, abolish_table/1))
	;  abolish_table_(Spec, M)
	).

abolish_table_((A,B), M) :- !,
	abolish_table(M:A),
	abolish_table(M:B).
abolish_table_(Name//Arity, M) :-
	atom(Name), integer(Arity), Arity >= 0, !,
	Arity2 is Arity + 2,
	abolish_table_(Name/Arity2, M).
abolish_table_(Name/Arity, M) :-
	atom(Name), integer(Arity), Arity >= 0, !,
	functor(Test, Name, Arity),
	(  '$tbl_specs'(M, Test, M1, _) ->
	   '$tbl_abolish'(M1, Name, Arity)
	;  % Silently doing nothing here hides a typo, and the caller
	   % believes stale answers were dropped when they were not.
	   throw(error(existence_error(table, Name/Arity), abolish_table/1))
	).
abolish_table_(Spec, _) :-
	throw(error(type_error(predicate_indicator, Spec), abolish_table/1)).

% abolish_table_subgoals(:Subgoal) drops every table whose call unifies
% with Subgoal, as in SWI: none is no error.

abolish_table_subgoals(Goal0) :-
	(  '$tbl_called'(Goal0, M, Goal, _) ->
	   '$tbl_handles'(Hs),
	   forall(( member(T, Hs), '$tbl_variant'(T, M, V), \+ V \= Goal ), '$tbl_abolish_table'(T))
	;  true
	).

% For library(tables): the template its get_returns/2 and the like unify
% with an answer, as SWI's, ret/N of the call's variables with moded
% arguments last; and an answer of table T in V, with Es its delay
% element when it is conditional, without making the caller's answer so.

tbl_return(T, V, Ret) :-
	(  '$tbl_table_specs'(T, specs(_, _, _, _, Modes)), Modes \== [] ->
	   V =.. [_|Args],
	   moded_split(Args, 1, Modes, Keys, Moded),
	   term_variables(Keys, Vs),
	   append(Vs, Moded, All)
	;  term_variables(V, All)
	),
	Ret =.. [ret|All].

moded_split([], _, _, [], []).
moded_split([A|As], I, Modes, Keys, Moded) :-
	I1 is I + 1,
	(  memberchk(I-_, Modes) ->
	   Moded = [A|Moded1], Keys = Keys1
	;  Keys = [A|Keys1], Moded = Moded1
	),
	moded_split(As, I1, Modes, Keys1, Moded1).

tbl_answer(T, V, Es) :-
	(  nb_current('$tbl_delays', D0) -> true ; D0 = [] ),
	b_setval('$tbl_delays', []),
	'$tbl_get_answer'(T, V),
	b_getval('$tbl_delays', Es),
	b_setval('$tbl_delays', D0).

% An answer's delay lists, each as goals the latest first, as SWI lists them, for module M.

tbl_delay_lists([], _, []).
tbl_delay_lists([E], M, DLs) :-
	answer_delays(E, 0, DLs0),
	findall(Gs, ( member(DL, DLs0), reverse(DL, Es), maplist(delay_goal(own(M)), Es, Gs) ), DLs).

% current_table(:Variant, -Trie) enumerates the tables, complete or not, of
% the predicates the caller's module defines, or M's for M:Variant, or every
% module's if M is unbound; as in SWI a bound Variant is a deterministic
% variant lookup.

current_table(Variant0, Trie) :-
	'$tbl_caller'(M0),
	in_module(Variant0, M0, M, Variant),
	'$tbl_handles'(Handles),
	current_table_(Variant, M, Handles, Trie).

current_table_(Variant, M, Handles, Trie) :-
	( var(Variant) ; var(M) ), !,
	member(Trie, Handles),
	'$tbl_variant'(Trie, M, Variant).
current_table_(Variant, M, Handles, Trie) :-
	member(Trie, Handles),
	'$tbl_variant'(Trie, M, V),
	variant(V, Variant), !,
	V = Variant.

% --- driver ---

% What a table's wrapper runs, its predicate's only clause of its own.
% The table is of the module Worker is bound to. start_tabling/3 is given
% the table's specs too, see wrapper//5.

start_tabling(Wrapper, Worker) :-
	(  current_prolog_flag(tabling, false) ->
	   call(Worker)
	;  native_start_tabling(Wrapper, Worker)
	).

start_tabling(Wrapper, Worker, Specs) :-
	(  current_prolog_flag(tabling, false) ->
	   call(Worker)
	;  native_start_tabling(Wrapper, Worker, Specs)
	).

%
% NB. every shift/1 sits in final-call position of its own clause: the
% continuation capture walks pending goals frame by frame, and keeping
% shifts out of compiled control constructs keeps the captured
% continuations exact.

native_start_tabling(Wrapper, Worker) :-
	'$tbl_variant_table'(Wrapper, Worker, T, S),
	start_tabling_(S, T, Wrapper, Worker).

% A fresh table needs its mode spec (":- table path(_,_,min)") installed
% before anything can be added to it - S == fresh means this is the FIRST
% call for this variant, the only time the table is still empty. A table
% without specs has no such step: in deeply nested tabling (a fresh variant
% called from inside another) apply_table_specs/3's frame cost ~1 KB per
% nesting level, measured as a 15% peak-RSS regression on a 50k-deep
% benchmark.

native_start_tabling(Wrapper, Worker, Specs) :-
	'$tbl_variant_table'(Wrapper, Worker, T, S),
	(  S == fresh ->
	   apply_table_specs(Specs, Wrapper, T)
	;  true
	),
	start_tabling_(S, T, Wrapper, Worker).

apply_table_specs([], _, _).
apply_table_specs(specs(Incremental, Shared, Mask, Op, _), Wrapper, T) :-
	(  Mask =\= 0 ->
	   '$tbl_set_moded'(T, Mask, Op)
	;  true
	),
	(  Incremental == true ->
	   '$tbl_set_incremental'(T)
	;  true
	),
	(  Shared == true ->
	   '$tbl_set_shared'(T, Wrapper)
	;  true
	).

start_tabling_(complete, T, Wrapper, _Worker) :-
	'$tbl_get_answer'(T, Wrapper).
start_tabling_(active, T, Wrapper, _Worker) :-
	shift(call_info(Wrapper, T)).
% A fresh variant is COMPLETED in its own (possibly nested) SCC rather
% than suspending the consumer. Suspension needs the consumer's
% continuation to be capturable, which it is not when the tabled call
% sits inside findall/3, setof/3 or any other collector holding state in
% C. Completing the subgoal side-steps that entirely.
%
% If the SCC turns out to depend on an outer one (a genuine cycle across
% the nesting) its tables are merged into the parent by '$tbl_pop_scc'
% and the consumer suspends after all, deferring to the outer leader.
% Inside findall/3 or with_output_to/2 that shift raises
% existence_error(reset, _), as SWI's.
%
% On an exception escaping, tables created under this SCC are left
% half-built and marked active; without a rollback a later call would
% suspend on a table nobody is going to complete (and silently fail).
% '$call_cleanup'/3 takes the rollback's ball as catch/3 would, and also
% the abort that catch/3 passes by: an abort/0 a catch/3 inside has
% recovered from, or a task actor's kill.

start_tabling_(fresh, T, Wrapper, Worker) :-
	'$tbl_push_scc'(T),
	'$call_cleanup'(( '$tbl_set_status'(T, active),
	        (  catch(reset(Worker, Ball0, Cont), E, worker_error(E)),
	           delim_(Cont, Ball0, T, Wrapper),
	           !
	        ;  true
	        ),
	        completion
	      ), Ball,
	      ( '$tbl_reset_incomplete', '$tbl_pop_scc'(_), throw(Ball) )),
	'$tbl_pop_scc'(Escaped),
	run_scc_(Escaped, T, Wrapper).

run_scc_(true, T, Wrapper) :-
	shift(call_info(Wrapper, T)).
run_scc_(false, T, Wrapper) :-
	'$tbl_get_answer'(T, Wrapper).

% One producer step. A completed worker records an answer and a shifted
% worker a dependency on the table it suspended on, and both FAIL for
% the producer to go on - except an answer that settles a ground call:
% the step succeeds and the producer is cut, its other clauses unrun.
% That is early completion, how SWI and XSB stop on p29, whose rest
% would never end. dep/4 packs
% SourceCall, continuation and target wrapper in ONE term so they keep
% sharing variables through the image copy. A tnot/1 that has to wait
% shifts neg_call/1 instead, a negative suspension resumed only at the
% fixpoint (item 6) but kept in the same shape.
%
% Exceptions raised by a worker fail that producer branch, as in the
% reference (Desouter) library. Eg. a worker calling setof/3 with its
% output argument bound to a non-list: Trealla's ISO-strict setof
% throws where lenient systems fail, and tabling must not surface a
% difference. tnot/1's own errors are the exception, and so are a moded
% argument bound at call, a suspension from inside findall/3 or
% with_output_to/2, and a refused update to an incremental predicate a
% table being computed has called: failing the branch would turn a
% misuse into a wrong answer, as SWI does not. Running out of memory
% goes on for the same reason. An unwind (abort/0,
% task_cancel/1) goes on too, so the '$call_cleanup'/3 above resets the tables.

delim(T, Wrapper, Worker) :-
	catch(reset(Worker, Ball, Cont), E, worker_error(E)),
	delim_(Cont, Ball, T, Wrapper),
	!.

worker_error(E) :-
	(  ( misuse_error(E) ; E = error(unwind(_), _) ) ->
	   throw(E)
	;  '$tbl_note_exception',
	   fail
	).

misuse_error(E) :-
	(  subsumes_term(error(permission_error((tnot), _, _), (tnot)/1), E)
	;  subsumes_term(error(instantiation_error, (tnot)/1), E)
	;  subsumes_term(error(type_error(callable, _), (tnot)/1), E)
	;  subsumes_term(error(existence_error(reset, _), shift/1), E)
	;  subsumes_term(error(permission_error(update, variant, _), _), E)
	;  subsumes_term(error(resource_error(memory), _), E)
	;  subsumes_term(error(uninstantiation_error(_), _/_), E),
	   E = error(_, Name/Arity),
	   moded_predicate(Name, Arity)
	), !.

moded_predicate(Name, Arity) :-
	atom(Name), integer(Arity),
	functor(Head, Name, Arity),
	current_module(M),
	'$tbl_specs'(M, Head, M, specs(_, _, Mask, _, _)),
	Mask =\= 0.

delim_(none, _, T, Wrapper) :-
	'$tbl_add_answer'(T, Wrapper).
delim_(cont(C), call_info(Answer, SrcT), T, Wrapper) :-
	'$tbl_add_suspension'(SrcT, dep(call_info(Answer, SrcT), C, Wrapper, T)).
delim_(cont(C), neg_call(SrcT), T, Wrapper) :-
	'$tbl_add_neg_suspension'(SrcT, dep(call_info(_, SrcT), C, Wrapper, T)).

% Run to fixpoint: drain tables until no work remains, then complete
% every table created under this leader. With no other work left, the
% tnot/1 calls still waiting come off the worklist as one more batch
% (item 6): each resumes with the negation in its delay list, which can
% give conditional answers and so more work. Simplification and answer
% completion settle them at completion.

completion :-
	(  '$tbl_pop_worklist'(T) ->
	   (  '$tbl_wkl_work'(T, Answer, dep(call_info(Answer, _), C, W, TT)),
	      delim(TT, W, C),
	      fail
	   ;  true
	   ),
	   completion
	;  % A fixpoint in which some worker threw may have collected only
	   % part of the answers; caching that as complete would make the
	   % error permanent. Roll those tables back so a later call
	   % recomputes instead.
	   (  '$tbl_saw_exception' ->
	      '$tbl_reset_incomplete'
	   ;  '$tbl_scc_escaped' ->
	      % This SCC depends on an outer one, so this fixpoint saw only
	      % part of the answers. Leave the tables active for
	      % '$tbl_pop_scc' to merge into the parent, which completes
	      % them once it has seen the rest. Marking them complete here
	      % caches a partial table permanently.
	      true
	   ;  '$tbl_mark_all_complete'
	   )
	).

% --- tnot/1: tabled negation, well-founded semantics ---
%
% DESIGN-tabling-phase2.md item 6, stages A to C. Goal's table is
% completed first if it can be, then negated: existentially when Goal
% is not ground, as in SWI. An unconditional answer makes tnot/1 fail
% and no answer at all makes it succeed. A table that cannot complete
% first is in a loop through this negation, so the caller suspends on
% it and the leader delays the negation at its fixpoint: the answers it
% leads to are conditional until simplification and answer completion
% decide them, and those they cannot decide are undefined. A complete
% table holding only such answers delays the negation the same way.
%
% Every shift/1 below is in final-call position along the whole path
% from tnot/1, as the driver's are, and the paths that may shift branch
% by clause rather than by if-then-else.

tnot(Goal) :-
	(  '$tbl_called'(Goal, M, G, Specs) ->
	   true
	;  '$tbl_caller'(C),
	   in_module(Goal, C, M0, G0),
	   tnot_misuse(M0, G0)
	),
	current_prolog_flag(tabling, Flag),
	tnot_(Flag, G, M, Specs).

tnot_misuse(M, Goal) :-
	(  ( var(Goal) ; var(M) ) ->
	   throw(error(instantiation_error, (tnot)/1))
	;  \+ callable(Goal) ->
	   throw(error(type_error(callable, Goal), (tnot)/1))
	;  \+ atom(M) ->
	   throw(error(type_error(atom, M), (tnot)/1))
	;  functor(Goal, Name, Arity),
	   (  M == user -> PI = Name/Arity ; PI = M:Name/Arity ),
	   throw(error(permission_error((tnot), non_tabled_procedure, PI), (tnot)/1))
	).

tnot_(false, G, M, _) :-
	\+ M:G.
tnot_(true, G, M, Specs) :-
	'$tbl_variant_table'(G, M:G, T, S),
	tnot_status_(S, T, G, M, Specs).

tnot_status_(complete, T, _, _, _) :-
	'$tbl_answer_state'(T, A),
	tnot_complete_(A, T).
tnot_status_(active, T, _, _, _) :-
	'$tbl_answer_state'(T, A),
	tnot_incomplete_(A, T).
% A copy of start_tabling_(fresh, ...) that negates where that one
% answers: kept apart so the positive path gains no frame per level.
tnot_status_(fresh, T, G, M, Specs) :-
	apply_table_specs(Specs, G, T),
	'$tbl_worker_head'(M, G, Worker0),
	Worker = M:Worker0,
	'$tbl_push_scc'(T),
	'$call_cleanup'(( '$tbl_set_status'(T, active),
	        (  catch(reset(Worker, Ball0, Cont), E, worker_error(E)),
	           delim_(Cont, Ball0, T, G),
	           !
	        ;  true
	        ),
	        completion
	      ), Ball,
	      ( '$tbl_reset_incomplete', '$tbl_pop_scc'(_), throw(Ball) )),
	'$tbl_pop_scc'(Escaped),
	'$tbl_answer_state'(T, A),
	tnot_fresh_(Escaped, A, T).

tnot_fresh_(false, A, T) :-
	tnot_complete_(A, T).
tnot_fresh_(true, A, T) :-
	tnot_incomplete_(A, T).

tnot_complete_(none, _).
tnot_complete_(conditional, T) :-
	'$tbl_delay_neg'(T).

tnot_incomplete_(none, T) :-
	shift(neg_call(T)).
tnot_incomplete_(conditional, T) :-
	shift(neg_call(T)).

% call_delays(:Goal, -Delays) - Goal, with Delays the conjunction of
% literals its answer is conditional on, the latest first: true when it
% is unconditional, as in SWI. Delays still undecided once their tables
% are complete are undefined. A literal of another module's predicate is
% qualified with that.

call_delays(Goal, Delays0) :-
	'$tbl_caller'(C),
	in_module(Delays0, C, M, Delays),
	call_delays_(Goal, C, D),
	delays_goals(D, own(M), Delays).

call_delays_(Goal, C, D) :-
	(  nb_current('$tbl_delays', D0) -> true ; D0 = [] ),
	b_setval('$tbl_delays', []),
	call(C:Goal),
	b_getval('$tbl_delays', D),
	append(D, D0, D1),
	b_setval('$tbl_delays', D1).

delays_goals([], _, true).
delays_goals([E|Es], View, Delays) :-
	delay_goal(View, E, G),
	delays_goals_(Es, View, G, Delays).

delays_goals_([], _, G, G).
delays_goals_([E|Es], View, G0, Delays) :-
	delay_goal(View, E, G),
	delays_goals_(Es, View, (G, G0), Delays).

% A delay element as a goal, qualified unless View is own(M) and M defines
% it, as SWI shows delays, or sees(M) and a call in M would be of it, as it
% shows a residual program.

delay_goal(View, E, G) :-
	'$tbl_delem_goal'(E, G0),
	unqualified(G0, View, G).

unqualified(tnot(G0), View, G) :- !,
	G = tnot(G1),
	unqualified(G0, View, G1).
unqualified(M:G0, View, G) :-
	(  View = own(M) -> G = G0
	;  View = sees(M0), '$tbl_specs'(M0, G0, M1, _), M1 == M -> G = G0
	;  G = M:G0
	).
unqualified(undefined, _, undefined).

% --- the residual program (item 6 stage D), as in SWI's library(wfs) ---
%
% delays_residual_program(+Delays, -Program): Program lists, as
% Head :- Body, each undefined answer Delays depends on, directly or
% through the answers its own delays name. Body is the answer's delay
% lists, disjoined. Answers that hold outright do not appear, nor does
% undefined/0's own clause.

delays_residual_program(Delays0, Program0) :-
	'$tbl_caller'(C),
	in_module(Delays0, C, M0, Delays),
	in_module(Program0, C, M, Program),
	delays_elems(Delays, M0, Es, []),
	residual_program(Es, sees(M), [], _, Program, []).

% call_residual_program(:Goal, -Program): Goal, with the residual program
% of its delays.

call_residual_program(Goal, Program0) :-
	'$tbl_caller'(C),
	in_module(Program0, C, M, Program),
	call_delays_(Goal, C, D),
	reverse(D, Es),
	residual_program(Es, sees(M), [], _, Program, []).

% answer_residual(:Goal, -Residual): an answer already in a table of Goal,
% with Residual its delays, true if it holds outright. Tables are read,
% never created, and the caller's answer stays unconditional.

answer_residual(Goal0, Residual0) :-
	'$tbl_caller'(C),
	in_module(Goal0, C, M0, Goal),
	in_module(Residual0, C, MR, Residual),
	(  ( var(M0) ; var(Goal) ) -> throw(error(instantiation_error, answer_residual/2))
	;  callable(Goal) -> true
	;  throw(error(type_error(callable, Goal), answer_residual/2))
	),
	(  '$tbl_specs'(M0, Goal, M, _) -> true
	;  ( M0 == user -> Culprit = Goal ; Culprit = M0:Goal ),
	   throw(error(permission_error(answer_residual, non_tabled_procedure, Culprit), answer_residual/2))
	),
	'$tbl_handles'(Hs0),
	reverse(Hs0, Hs),
	member(T, Hs),
	'$tbl_variant'(T, M, Goal),
	(  nb_current('$tbl_delays', D0) -> true ; D0 = [] ),
	b_setval('$tbl_delays', []),
	'$tbl_get_answer'(T, Goal),
	b_getval('$tbl_delays', D),
	b_setval('$tbl_delays', D0),
	(  D = [E] -> answer_body(E, sees(MR), Residual) ; Residual = true ).

delays_elems(G, _) -->
	{ var(G), throw(error(instantiation_error, delays_residual_program/2)) }.
delays_elems(M:G, _) --> !,
	delays_elems(G, M).
delays_elems((A, B), M) --> !,
	delays_elems(A, M),
	delays_elems(B, M).
delays_elems((A ; B), M) --> !,
	delays_elems(A, M),
	delays_elems(B, M).
delays_elems(true, _) --> !.
delays_elems(tnot(G0), M0) --> !,
	{ in_module(G0, M0, M, G) },
	delay_elem(M, G, true).
delays_elems(G, M) -->
	delay_elem(M, G, false).

delay_elem(M, G, Neg) -->
	(  { catch('$tbl_goal_delem'(M, G, Neg, E), _, fail) } -> [E] ; [] ).

% Each answer once: a negation stands for its table's undefined answers.

residual_program([], _, Done, Done) --> [].
residual_program([E|Es], View, Done0, Done) -->
	(  { memberchk(E, Done0) } ->
	   { Done1 = Done0 }
	;  { E = neg(_) } ->
	   { '$tbl_delem_answers'(E, As) },
	   residual_program(As, View, [E|Done0], Done1)
	;  residual_clause(E, View, [E|Done0], Done1)
	),
	residual_program(Es, View, Done1, Done).

% Once per head too, as in SWI: the same answer can be reached through
% tables of different calls.

residual_clause(E, View, Done0, Done) -->
	{ delay_goal(View, E, Head),
	  answer_delays(E, 0, DLs) },
	(  { DLs == [] ; Head == undefined ; member(h(H), Done0), H =@= Head } ->
	   { Done = Done0 }
	;  { dls_body(DLs, View, Body),
	     dls_elems(DLs, Es) },
	   [(Head :- Body)],
	   residual_program(Es, View, [h(Head)|Done0], Done)
	).

answer_delays(E, N, DLs) :-
	(  '$tbl_answer_delays'(E, N, DL) ->
	   DLs = [DL|DLs1],
	   N1 is N + 1,
	   answer_delays(E, N1, DLs1)
	;  DLs = []
	).

% The elements in the order the body shows them.

dls_elems([], []).
dls_elems([DL|DLs], Es) :-
	reverse(DL, Es1),
	dls_elems(DLs, Es2),
	append(Es1, Es2, Es).

answer_body(E, View, Body) :-
	answer_delays(E, 0, DLs),
	(  DLs == [] -> Body = true ; dls_body(DLs, View, Body) ).

dls_body([DL], View, Body) :- !,
	delays_goals(DL, View, Body).
dls_body([DL|DLs], View, (Body ; Bodies)) :-
	delays_goals(DL, View, Body),
	dls_body(DLs, View, Bodies).

% The toplevel's side, by way of '$tbl_dump_delays'/1: an undefined
% answer's residual program before its bindings, and its delays after
% them in place of true, or just undefined if the flag
% toplevel_list_wfs_residual_program is false. Clauses are laid out as
% SWI lays them out.

dump_delays_(program) :-
	(  current_prolog_flag(toplevel_list_wfs_residual_program, true),
	   nb_current('$tbl_delays', Es),
	   residual_program(Es, sees(user), [], _, Program, []),
	   Program \== [] ->
	   write('% WFS residual program'), nl,
	   list_residual(Program)
	;  true
	).
dump_delays_(goal) :-
	(  current_prolog_flag(toplevel_list_wfs_residual_program, true),
	   nb_current('$tbl_delays', Es) ->
	   delays_goals(Es, sees(user), G),
	   residual_goal(G)
	;  write(undefined)
	).

list_residual([]).
list_residual([(Head :- Body)|Cs]) :-
	\+ \+ ( numbervars(Head-Body, 0, _),
	        write('    '), residual_goal(Head), write(' :-'), nl,
	        write('        '), residual_body(Body, 8), write('.'), nl
	      ),
	list_residual(Cs).

% Body from the cursor, its later lines at Indent.

residual_body((A, B), I) :- !,
	residual_body(A, I), write(','), nl,
	tab(I), residual_body(B, I).
residual_body((A ; B), I) :- !,
	I4 is I + 4,
	write('(   '), residual_body(A, I4),
	residual_disj(B, I, I4), nl,
	tab(I), write(')').
residual_body(G, _) :-
	residual_goal(G).

residual_disj((A ; B), I, I4) :- !,
	nl, tab(I), write(';   '), residual_body(A, I4),
	residual_disj(B, I, I4).
residual_disj(A, I, I4) :-
	nl, tab(I), write(';   '), residual_body(A, I4).

residual_goal(G) :-
	write_term(G, [quoted(true), numbervars(true)]).

% undefined/0, as in SWI and XSB: a tabled atom that is neither true nor
% false. Tabled by hand, since this library's own clauses load before
% its term_expansion does.

undefined :-
	tabling:start_tabling(undefined, 'undefined tabled').

'undefined tabled' :-
	tnot(undefined).

% '$tbl_pred_modes'(+Head, -Modes): what predicate_property/2 reports
% of a tabled predicate as tabled(Mode), as SWI does.

'$tbl_pred_modes'(Head0, Modes) :-
	in_module(Head0, user, M, Head),
	callable(Head),
	(  var(M) ->
	   current_module(M),
	   '$tbl_specs'(M, Head, M, Specs)
	;  '$tbl_specs'(M, Head, _, Specs)
	),
	findall(Mode, tbl_pred_mode(Specs, Mode), Modes).

tbl_pred_mode(_, variant).
tbl_pred_mode(specs(true, _, _, _, _), incremental).
tbl_pred_mode(specs(_, true, _, _, _), shared).

% --- (:- table f/N) directive + clause renaming ---
%
% The directive becomes the predicate's wrapper, a clause that runs
% start_tabling/2,3 on its worker, and the clauses that follow become the
% worker's. The predicate is tabled from when the wrapper enters the
% database, in whichever module that is, until a file loaded again or the
% like takes it out (see set_tabled_in_db() in src/module.c), so there is
% nothing else to keep in step with it.

wrappers(Specs) -->
	{ loading_module(M) },
	wrappers(Specs, M, false, false).

% wrappers(+Specs, +Module, +Incremental, +Shared): the last two are what
% "as Options" around Specs has asked for.

wrappers(Var, _, _, _) --> { var(Var), !, throw(error(instantiation_error, (table)/1)) }.
wrappers(M:Spec, _, Inc, Sh) --> !,
	{ (  atom(M) -> true
	  ;  var(M) -> throw(error(instantiation_error, (table)/1))
	  ;  throw(error(type_error(atom, M), (table)/1))
	  ) },
	wrappers(Spec, M, Inc, Sh).
wrappers((A,B), M, Inc, Sh) --> !,
	wrappers(A, M, Inc, Sh),
	wrappers(B, M, Inc, Sh).
% ":- table Spec as Options" takes `incremental` and `shared`; anything else is a domain_error, not silently ignored.
% Every spec of "(p/1, q/1) as incremental" takes the options, as in SWI.
wrappers(Spec as Options, M, Inc0, Sh0) --> !,
	{ table_options(Options, Inc0, Inc, Sh0, Sh) },
	wrappers(Spec, M, Inc, Sh).
% A bare name is Name/0, as in SWI.
wrappers(Name, M, Inc, Sh) --> { atom(Name) }, !,
	wrapper(Name, 0, [], M, Inc, Sh).
% A DCG non-terminal Name//Arity tables the underlying Name/(Arity+2).
% The clauses themselves reach the rename hook already DCG-translated,
% so only the arity mapping is needed here.
wrappers(Name//Arity, M, Inc, Sh) -->
	{ atom(Name), integer(Arity), Arity >= 0, !,
	  Arity2 is Arity + 2 },
	wrapper(Name, Arity2, [], M, Inc, Sh).
wrappers(Name/Arity, M, Inc, Sh) -->
	{ atom(Name), integer(Arity), Arity >= 0 }, !,
	wrapper(Name, Arity, [], M, Inc, Sh).
% Answer subsumption (item 2 - DESIGN-tabling-phase2.md): a mode spec
% like path(_,_,min) - same functor/arity as the predicate itself, so
% it can never be confused with Name/Arity or Name//Arity above, which
% require the OUTER functor to literally be '/' or '//'. Excluding
% those shapes here too (and `as`/2 and `:`/2, handled just above) means
% a malformed Name/Arity (eg. foo/bar, Arity not an integer) reaches the
% last clause and table_spec_error/1 rather than being silently misread
% as a mode spec for a predicate confusingly named '/'.
%
% The modes are SWI's. An argument written `_`, `index` or `+` is part
% of the dedup KEY; the others are moded, and a new answer for a key
% joins the stored one in each: `first` (or `-`) keeps the stored
% value, `last` takes the new one, `min` and `max` compare in standard
% order, `sum` adds, lattice(PI) calls PI(Old, New, Joined) and po(PI)
% keeps the old value if PI(Old, New) holds. Anything else is a
% domain_error, where it used to be taken as part of the key. No moded
% argument (eg. path(_,_,_), pure documentation of arity) is plain
% tabling, matching SWI's leniency. A moded argument must be unbound
% when called, as in SWI: bound, it would make a table of its own and
% answer as if that value were the best.
wrappers(Spec, M, Inc, Sh) -->
	{ table_mode_spec(Spec), !,
	  Spec =.. [Name|SpecArgs],
	  functor(Spec, Name, Arity),
	  table_modes(SpecArgs, 1, M, Modes) },
	wrapper(Name, Arity, Modes, M, Inc, Sh).
% Last: anything else is a malformed spec.
wrappers(Spec, _, _, _) --> { table_spec_error(Spec) }.

table_options(Options, _, _, _, _) :-
	var(Options), !,
	throw(error(instantiation_error, (table)/1)).
table_options((A,B), Inc0, Inc, Sh0, Sh) :- !,
	table_options(A, Inc0, Inc1, Sh0, Sh1),
	table_options(B, Inc1, Inc, Sh1, Sh).
table_options(incremental, _, true, Sh, Sh) :- !,
	compatible_options(true, Sh).
table_options(shared, Inc, Inc, _, true) :- !,
	compatible_options(Inc, true).
table_options(Option, _, _, _, _) :-
	throw(error(domain_error(table_option, Option), (table)/1)).

% Publication promises a completed table is never written again;
% invalidation does exactly that. Together they would let one
% thread free answers another is walking, so refuse rather than
% offer a combination that is silently unsafe.

compatible_options(Inc, Sh) :-
	(  Inc == true, Sh == true ->
	   throw(error(domain_error(table_option, incremental_and_shared), (table)/1))
	;  true
	).

% wrapper(+Name, +Arity, +Modes, +Module, +Incremental, +Shared): the
% wrapper clause. A table without modes or options has start_tabling/2 in
% it, and another start_tabling/3 with specs(Incremental, Shared, Mask, Op,
% Modes). Mask has a bit per moded argument: C does a single first, last,
% min or max itself and leaves the rest, Op join, to '$tbl_moded_join'.
%
% Tabling a predicate again is nothing to do unless it gives an option the
% table didn't have: then the new wrapper replaces the one there.

wrapper(Name, Arity, Modes0, M, Inc0, Sh0) -->
	{ functor(Head, Name, Arity),
	  (  '$tbl_specs'(M, Head, M, Old) ->
	     again_specs(Old, Modes, Inc0, Inc, Sh0, Sh),
	     compatible_options(Inc, Sh)
	  ;  Old = none, Modes = Modes0, Inc = Inc0, Sh = Sh0
	  ),
	  table_specs(Modes, Inc, Sh, Specs) },
	(  { Specs == Old } ->
	   []
	;  { wrapper_clause(Name, Arity, Head, Modes, Specs, Clause),
	     loading_module(L),
	     (  L == M -> Clause1 = Clause
	     ;  Clause = (H :- B), Clause1 = (M:H :- B)
	     ) },
	   [Clause1]
	).

again_specs([], [], Inc, Inc, Sh, Sh).
again_specs(specs(Inc1, Sh1, _, _, Modes), Modes, Inc0, Inc, Sh0, Sh) :-
	(  Inc1 == true -> Inc = true ; Inc = Inc0 ),
	(  Sh1 == true -> Sh = true ; Sh = Sh0 ).

table_specs([], false, false, []) :- !.
table_specs(Modes, Inc, Sh, specs(Inc, Sh, Mask, Op, Modes)) :-
	mode_mask(Modes, 0, Mask),
	(  Modes = [_-Op0], memberchk(Op0, [first, last, min, max]) -> Op = Op0 ; Op = join ).

% A moded table first checks that its moded arguments are unbound. The
% goal is qualified, as a program can have a start_tabling of its own.

wrapper_clause(Name, Arity, Head, Modes, Specs, (Head :- Body)) :-
	Head =.. [Name|Args],
	atom_concat(Name, ' tabled', WorkerName),
	Worker =.. [WorkerName|Args],
	(  Specs == [] -> Goal = start_tabling(Head, Worker) ; Goal = start_tabling(Head, Worker, Specs) ),
	(  Modes == [] ->
	   Body = tabling:Goal
	;  findall(P, member(P-_, Modes), Ps),
	   moded_args(Ps, Head, Vs),
	   vars_test(Vs, Test),
	   Body = ((Test -> true ; tabling:moded_unbound(Vs, Name/Arity)), tabling:Goal)
	).

% A mode spec is any compound but Name/Arity and Name//Arity.

table_mode_spec(Spec) :-
	compound(Spec),
	functor(Spec, Name, Arity),
	\+ (Name == (/), Arity == 2),
	\+ (Name == (//), Arity == 2).

% A malformed Name/Arity or Name//Arity, or anything else that is no table spec, named in its error as dynamic/1
% names it. It matched no clause, so the directive ran as an undefined table/1 goal and raised existence_error.

table_spec_error(Spec) :-
	(	var(Spec) ->
		throw(error(instantiation_error, (table)/1))
	;	( Spec = Name/Arity ; Spec = Name//Arity ) ->
		(	var(Name) -> throw(error(instantiation_error, (table)/1))
		;	var(Arity) -> throw(error(instantiation_error, (table)/1))
		;	\+ atom(Name) -> throw(error(type_error(atom, Name), (table)/1))
		;	\+ integer(Arity) -> throw(error(type_error(integer, Arity), (table)/1))
		;	throw(error(domain_error(not_less_than_zero, Arity), (table)/1))
		)
	;	throw(error(type_error(predicate_indicator, Spec), (table)/1))
	).

table_modes([], _, _, []).
table_modes([A|As], I, M, Modes) :-
	I1 is I + 1,
	(  index_mode(A) ->
	   Modes = Rest
	;  table_mode(A, M, Mode) ->
	   Modes = [I-Mode|Rest]
	;  throw(error(domain_error(tabled_mode, A), (table)/1))
	),
	table_modes(As, I1, M, Rest).

index_mode(A) :- var(A), !.
index_mode(index).
index_mode(+).

table_mode(Mode, _, _) :- var(Mode), !, fail.
table_mode(first, _, first).
table_mode(-, _, first).
table_mode(last, _, last).
table_mode(min, _, min).
table_mode(max, _, max).
table_mode(sum, _, sum).
table_mode(lattice(PI), M, lattice(G)) :- mode_pred(PI, M, 3, lattice_arity, G).
table_mode(po(PI), M, po(G)) :- mode_pred(PI, M, 2, po_arity, G).

% The predicate a lattice/1 or po/1 mode names, as Module:Name: given as
% Name, Name/Arity, a head of that arity, or any of these qualified, M
% being the table's module. A wrong arity is SWI's domain_error.

mode_pred(PI, _, _, _, _) :- var(PI), !, fail.
mode_pred(M:PI, _, N, Kind, G) :- !, atom(M), mode_pred(PI, M, N, Kind, G).
mode_pred(PI, M, N, Kind, M:Name) :-
	(  atom(PI) -> Name = PI
	;  PI = Name/N0 -> atom(Name), integer(N0)
	;  compound(PI), functor(PI, Name, N0)
	),
	(  var(N0) -> true
	;  N0 == N -> true
	;  throw(error(domain_error(Kind, N0), (table)/1))
	).

loading_module(M) :-
	prolog_load_context(module, M),
	M \== tabling,					% as it is when a program expands the directive itself, with expand_term/2
	!.
loading_module(user).

mode_mask([], Mask, Mask).
mode_mask([P-_|Modes], Mask0, Mask) :-
	(  P > 62 -> throw(error(representation_error(moded_argument_position), (table)/1)) ; true ),
	Mask1 is Mask0 \/ (1 << (P - 1)),
	mode_mask(Modes, Mask1, Mask).

moded_args([], _, []).
moded_args([P|Ps], Head, [V|Vs]) :-
	arg(P, Head, V),
	moded_args(Ps, Head, Vs).

% The check inline, as SWI has it: var/1 is all a correct call pays.

vars_test([V], var(V)) :- !.
vars_test([V|Vs], (var(V), Test)) :-
	vars_test(Vs, Test).

moded_unbound([], _).
moded_unbound([V|Vs], PI) :-
	(  var(V) -> moded_unbound(Vs, PI)
	;  throw(error(uninstantiation_error(V), PI))
	).

% '$tbl_moded_join'(+Handle, +New, +Old): continued from '$tbl_add_answer'
% when New arrives for a key that already holds Old in a table whose
% modes C does not join itself. Replaces Old if the join differs from
% it, and fails either way, as '$tbl_add_answer' does: a moded call is
% never ground, so its producer always goes on.

'$tbl_moded_join'(T, New, Old) :-
	'$tbl_table_specs'(T, specs(_, _, _, _, Modes)),
	New =.. [F|Args],
	join_args(Args, 1, Modes, Old, Joined0),
	Joined =.. [F|Joined0],
	Joined \== Old,
	'$tbl_moded_replace'(T, Joined),
	fail.

join_args([], _, _, _, []).
join_args([A|As], I, Modes, Old, [J|Js]) :-
	(  memberchk(I-M, Modes) ->
	   arg(I, Old, O),
	   mode_join(M, O, A, J)
	;  J = A
	),
	I1 is I + 1,
	join_args(As, I1, Modes, Old, Js).

mode_join(first, O, _, O).
mode_join(last, _, N, N).
mode_join(min, O, N, J) :- ( O @< N -> J = O ; J = N ).
mode_join(max, O, N, J) :- ( O @> N -> J = O ; J = N ).
mode_join(sum, O, N, J) :- J is O + N.
mode_join(lattice(G), O, N, J) :- call(G, O, N, J), !.
mode_join(po(G), O, N, J) :- ( call(G, O, N) -> J = O ; J = N ).

% rename_head(+Head, -NewHead): the head for a clause of Head's
% predicate being loaded, if it is tabled: its worker's.

rename_head(Head, NewHead) :-
	loading_module(M),
	'$tbl_worker_head'(M, Head, NewHead).

% For a head qualified with M. The qualifier is dropped when M is the
% module being loaded, as the body of an M:Head clause is wrapped in a
% call to the module it was read in.

rename_head(M, Head, NewHead) :-
	atom(M),
	'$tbl_worker_head'(M, Head, NewHead0),
	loading_module(L),
	(  L == M -> NewHead = NewHead0 ; NewHead = M:NewHead0 ).

% A wrapper is the tabled predicate's own.

wrapper_body(Body) :-
	nonvar(Body),
	(  Body = (A, B) ->
	   (  wrapper_body(A) -> true ; wrapper_body(B) )
	;  Body = tabling:Goal,
	   nonvar(Goal),
	   functor(Goal, start_tabling, _)
	).

% Active from here on - keep these clauses LAST.

user:term_expansion((:- table Preds), Clauses) :-
	nonvar(Preds),
	phrase(wrappers(Preds), Clauses).
user:term_expansion((Head :- Body), (NewHead :- Body)) :-
	callable(Head),
	rename_head(Head, NewHead),
	\+ wrapper_body(Body).
user:term_expansion((M:Head :- Body), (NewHead :- Body)) :-
	callable(Head),
	rename_head(M, Head, NewHead),
	\+ wrapper_body(Body).
user:term_expansion(M:Head, NewHead) :-
	callable(Head),
	Head \= (_ :- _),
	rename_head(M, Head, NewHead).
user:term_expansion(Head, NewHead) :-
	callable(Head),
	Head \= (:- _), Head \= (_ :- _),
	rename_head(Head, NewHead).

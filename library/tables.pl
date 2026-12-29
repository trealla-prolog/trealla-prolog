/**
SWI's library(tables): XSB's predicates for inspecting and abolishing
tables, over library(tabling). As in SWI, a table's answers are read
through ret/N of its call's variables, moded arguments last, and a
delay list is a list of goals, the latest first.
*/

:- module(tables, [
	abolish_all_tables/0, abolish_module_tables/1, abolish_table_pred/1,
	abolish_table_call/1, abolish_table_call/2, abolish_table_subgoals/2,
	tfindall/3, 't not'/1,
	get_call/3, get_calls/3, get_returns/2,
	get_returns_and_dls/3, get_returns_and_tvs/3,
	get_returns_for_call/2, get_residual/2,
	set_pil_on/0, set_pil_off/0,
	op(900, fy, tnot)]).

:- use_module(library(tabling)).
:- use_module(library(lists)).

:- meta_predicate(abolish_table_pred(:)).
:- meta_predicate(abolish_table_call(:)).
:- meta_predicate(abolish_table_call(:, +)).
:- meta_predicate(abolish_table_subgoals(:, +)).
:- meta_predicate(tfindall(+, 0, -)).
:- meta_predicate('t not'(0)).
:- meta_predicate(get_call(:, -, -)).
:- meta_predicate(get_calls(:, -, -)).
:- meta_predicate(get_returns_for_call(:, :)).
:- meta_predicate(get_returns_and_dls(+, -, :)).
:- meta_predicate(get_residual(:, -)).

abolish_all_tables :-
	tabling:abolish_all_tables.

abolish_module_tables(M) :-
	must_be(atom, M),
	'$tbl_handles'(Hs),
	forall(( member(T, Hs), '$tbl_variant'(T, M, _) ), '$tbl_abolish_table'(T)).

abolish_table_pred(PI0) :-
	'$tbl_caller'(C),
	tabling:in_module(PI0, C, M, PI),
	(  nonvar(PI), PI = N/A, atom(N), integer(A) -> functor(H, N, A)
	;  callable(PI) -> functor(PI, N, A), functor(H, N, A)
	;  throw(error(type_error(callable_or_predicate_indicator, PI0), abolish_table_pred/1))
	),
	abolish_table_subgoals(M:H).

abolish_table_call(Head) :-
	abolish_table_subgoals(Head).

abolish_table_call(Head, Options) :-
	abolish_table_subgoals(Head, Options).

% Both options abolish only the tables named, as in SWI.

abolish_table_subgoals(Head, Options) :-
	must_be(list, Options),
	(  Options == [] -> true
	;  memberchk(abolish_tables_transitively, Options) -> true
	;  memberchk(abolish_tables_singly, Options) -> true
	;  throw(error(domain_error([abolish_tables_transitively,abolish_tables_singly], Options), abolish_table_subgoals/2))
	),
	abolish_table_subgoals(Head).

tfindall(Template, Goal, Answers) :-
	findall(Template, Goal, Answers).

't not'(Goal0) :-
	'$tbl_caller'(C),
	tabling:in_module(Goal0, C, M, Goal),
	tnot(M:Goal).

set_pil_on.
set_pil_off.

% get_call/3 finds the table of a variant of CallTerm, get_calls/3 each
% one whose call unifies with it.

get_call(Goal0, T, Ret) :-
	'$tbl_called'(Goal0, M, Goal, _),
	current_table(M:Goal, T),
	tabling:tbl_return(T, Goal, Ret).

get_calls(Goal0, T, Ret) :-
	'$tbl_called'(Goal0, M, Goal, _),
	'$tbl_handles'(Hs0),
	reverse(Hs0, Hs),
	member(T, Hs),
	'$tbl_variant'(T, M, V),
	V = Goal,
	tabling:tbl_return(T, V, Ret).

get_returns(T, Ret) :-
	'$tbl_variant'(T, _, V),
	tabling:tbl_return(T, V, Ret),
	tabling:tbl_answer(T, V, _).

get_returns_and_tvs(T, Ret, TV) :-
	'$tbl_variant'(T, _, V),
	tabling:tbl_return(T, V, Ret),
	tabling:tbl_answer(T, V, Es),
	(  Es == [] -> TV = t ; TV = u ).

get_returns_and_dls(T, Ret, DLs0) :-
	'$tbl_caller'(C),
	tabling:in_module(DLs0, C, M, DLs),
	'$tbl_variant'(T, _, V),
	tabling:tbl_return(T, V, Ret),
	tabling:tbl_answer(T, V, Es),
	tabling:tbl_delay_lists(Es, M, DLs).

% As in SWI, read as a call would, so a conditional answer makes the
% caller's conditional too.

get_returns_for_call(Call0, Answer0) :-
	'$tbl_caller'(C),
	tabling:in_module(Answer0, C, M, Answer),
	tabling:in_module(Call0, C, MC, Call),
	current_table(MC:Call, T),
	'$tbl_variant'(T, M1, V),
	'$tbl_get_answer'(T, V),
	(  M1 == M -> Answer = V ; Answer = M1:V ).

% Each answer of a table whose call unifies with CallTerm, once for each
% of its delay lists; [] for one that holds outright.

get_residual(Goal0, DL) :-
	'$tbl_called'(Goal0, M, Goal, _),
	'$tbl_handles'(Hs0),
	reverse(Hs0, Hs),
	member(T, Hs),
	'$tbl_variant'(T, M, V),
	V = Goal,
	tabling:tbl_answer(T, V, Es),
	tabling:tbl_delay_lists(Es, M, DLs),
	(  DLs == [] -> DL = [] ; member(DL, DLs) ).

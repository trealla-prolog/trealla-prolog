% library(sqlite3): an in-memory database queried, its connection and statement as typed handles, and a closed
% connection raising rather than reaching freed memory. sqlite3_exec/3 gives each row to a closure, as text, and a
% closure that fails or raises stops the statements after it. Run by ../sqlite3_bindings.sh, which skips it where
% libsqlite3 or the FFI is missing.

:- use_module(library(sqlite3)).
:- use_module(library(yall)).
:- initialization(main).

:- dynamic(row/2).

keep(Values, Names) :- assertz(row(Values, Names)).
rows(Rows) :- findall(V-N, retract(row(V, N)), Rows).

count(C, N) :- sqlite3_exec(C, 'select count(*) from t', keep), rows([[N]-_]).

t(Label, Goal, Show) :-
	(   catch(Goal, E, true)
	->  (var(E) -> format("~w: ~q~n", [Label, Show]) ; format("~w: raised ~q~n", [Label, E]))
	;   format("~w: failed~n", [Label])
	).

% A handle error by its formal, type and context, as its culprit holds an address

handle_error(Goal, Shape) :-
	catch((Goal, Shape = no_error), error(E, Ctx), (E =.. [F, T|_], Shape = error(F, T, Ctx))).

main :-
	t(open, (sqlite3_open(':memory:', C, R1), foreign_handle(C, T1)), R1-T1),
	t(exec, (sqlite3_exec(C, 'create table t (a integer, b text); insert into t values (1, ''x''), (2, ''y'')', 0, 0, _, R2)), R2),
	t(query, findall(Row, sqlite3_query(C, 'select a, b from t order by a', Row, _), Rows), Rows),
	t(statement_type, (sqlite3_prepare_v2(C, 'select 1', -1, St, _, _), foreign_handle(St, T2), sqlite3_finalize(St, _)), T2),
	t(empty_sql, (sqlite3_prepare_v2(C, '', -1, St2, _, R3), (var(St2) -> S2 = none ; S2 = some)), R3-S2),
	t(finalize_twice, (sqlite3_prepare_v2(C, 'select 1', -1, St3, _, _), sqlite3_finalize(St3, _),
		handle_error(sqlite3_finalize(St3, _), H1)), H1),
	t(connection_as_statement, handle_error(sqlite3_step(C, _), H2), H2),
	t(exec_rows, (sqlite3_exec(C, 'select a, b from t order by a', keep), rows(Rs1)), Rs1),
	t(exec_null_empty_utf8, (sqlite3_exec(C, 'select null as n, \'\' as e, \'h\u00e9llo\' as "na\u00efve"', keep), rows(Rs2)), Rs2),
	t(exec_several, (sqlite3_exec(C, 'insert into t values (3, \'z\'); select count(*) from t', keep), rows(Rs3)), Rs3),
	t(exec_no_rows, (sqlite3_exec(C, 'select a from t where a > 9', keep), rows(Rs4)), Rs4),
	t(exec_sql_error, catch(sqlite3_exec(C, 'bad sql', keep), error(sqlite_error(Code, Msg), Ctx),
		(atom(Msg), Msg \== '')), Code-Ctx),
	t(exec_fail_stops, (\+ sqlite3_exec(C, 'select a from t; insert into t values (9, \'late\')', [_,_]>>fail),
		count(C, N1)), N1),
	t(exec_raise_stops, (catch(sqlite3_exec(C, 'select a from t; insert into t values (9, \'late\')',
		[_,_]>>throw(boom)), E1, true), count(C, N2)), E1-N2),
	t(exec_unbound, catch(sqlite3_exec(C, 'select 1', _), E2, true), E2),
	t(exec_nested, (sqlite3_exec(C, 'select 1', [[V],_]>>sqlite3_exec(C, 'select 2', [[W],_]>>assertz(row(V, W)))),
		rows(Rs5)), Rs5),
	t(close, sqlite3_close(C, R4), R4),
	t(closed_query, handle_error(sqlite3_query(C, 'select 1', _, _), H3), H3),
	t(close_twice, handle_error(sqlite3_close(C, _), H4), H4),
	t(exec_closed, handle_error(sqlite3_exec(C, 'select 1', keep), H5), H5).

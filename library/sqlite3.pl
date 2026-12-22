:- module(sqlite3, [
	sqlite3_query/4,
	sqlite3_exec/3,
	sqlite_flag/2
	]).

:- use_foreign_module('libsqlite3.so', [
	sqlite3_open([cstr,-ptr(sqlite3)], sint),
	sqlite3_exec([ptr(sqlite3),cstr,ptr,ptr,-ptr], sint),
	sqlite3_prepare_v2([ptr(sqlite3),cstr,ptr,-ptr(sqlite3_stmt),-ccstr], sint),
	sqlite3_step([ptr(sqlite3_stmt)], sint),
	sqlite3_finalize([free(sqlite3_stmt)], sint),
	sqlite3_column_count([ptr(sqlite3_stmt)], sint),
	sqlite3_column_name([ptr(sqlite3_stmt),sint], ccstr),
	sqlite3_column_type([ptr(sqlite3_stmt),sint], sint),
	sqlite3_column_int64([ptr(sqlite3_stmt),sint], sint),
	sqlite3_column_double([ptr(sqlite3_stmt),sint], double),
	sqlite3_column_text([ptr(sqlite3_stmt),sint], ccstr),
	sqlite3_close([free(sqlite3)], sint),
	sqlite3_free([ptr], void)
	]).

:- help(sqlite3_open(+atom,--stream,-integer),[iso(false),desc('Open an Sqlite3 database returning a connection (as a stream).')]).
:- help(sqlite3_exec(+stream,+atom,+integer,+integer,-integer,-integer),[iso(false),desc('Execute an SQL statement on an Sqlite3 database connection')]).
:- help(sqlite3_prepare_v2(+stream,+atom,+integer,-integer,-integer,-integer),[iso(false)]).
:- help(sqlite3_step(+stream,-integer),[iso(false)]).
:- help(sqlite3_finalize(+stream,-integer),[iso(false)]).
:- help(sqlite3_column_count(+stream,-integer),[iso(false)]).
:- help(sqlite3_column_name(+stream,+integer,-atom),[iso(false)]).
:- help(sqlite3_column_type(+stream,+integer,-integer),[iso(false)]).
:- help(sqlite3_column_int64(+stream,+integer,-integer),[iso(false)]).
:- help(sqlite3_column_double(+stream,+integer,-float),[iso(false)]).
:- help(sqlite3_column_text(+stream,+integer,-string),[iso(false)]).
:- help(sqlite3_close(+stream,-integer),[iso(false),desc('Close an Sqlite3 database connection.')]).

sqlite_flag('SQLITE_OK', 0).
sqlite_flag('SQLITE_ERROR', 1).
sqlite_flag('SQLITE_ABORT', 4).
sqlite_flag('SQLITE_BUSY', 5).
sqlite_flag('SQLITE_LOCKED', 6).
sqlite_flag('SQLITE_READONLY', 8).
sqlite_flag('SQLITE_FULL', 13).
sqlite_flag('SQLITE_ROW', 100).
sqlite_flag('SQLITE_DONE', 101).

sqlite_flag('SQLITE_INTEGER', 1).
sqlite_flag('SQLITE_FLOAT', 2).
sqlite_flag('SQLITE_TEXT', 3).
sqlite_flag('SQLITE_BLOB', 4).
sqlite_flag('SQLITE_NULL', 5).

:- help(sqlite_flag(+atom,-integer),[iso(false)]).

sqlite3_query(Conn, Sql, Cols, Names) :-
	sqlite_flag('SQLITE_OK', SQLITE_OK),
	sqlite_flag('SQLITE_ROW', SQLITE_ROW),
	sqlite3_prepare_v2(Conn, Sql, -1, Statement, _, Ret), Ret =:= SQLITE_OK,
	repeat,
		(	( sqlite3_step(Statement, Ret2), Ret2 =:= SQLITE_ROW ) -> get_row(Statement, Cols, Names)
		;	( !, sqlite3_finalize(Statement, _Ret), fail )
		).

:- help(sqlite3_query(+stream,+string,-list,-list),[iso(false),desc('Query an Sqlite3 database connection and return a row as a list of column values and a list of column names. Bactracking may return more rows.')]).

% Each row of each statement goes to Closure as text, as sqlite3_exec gives it. A closure that fails or raises
% stops SQLite, which would otherwise run the statements after, and is noted under the callback's address, which
% SQLite hands the callback as its first argument, for the call to fail or raise once SQLite returns.

:- meta_predicate(sqlite3_exec(+, +, 2)).
:- dynamic(exec_stop_/2).

sqlite3_exec(Conn, Sql, Closure) :-
	strip_module(Closure, _, G),
	(	var(G) -> throw(error(instantiation_error, sqlite3_exec/3)) ; true ),
	foreign_callback(sqlite3:exec_row_(Closure), [ptr, sint, ptr, ptr], sint, Cb),
	call_cleanup(exec_(Conn, Sql, Cb), (retractall(exec_stop_(Cb, _)), foreign_callback_free(Cb))).

:- help(sqlite3_exec(+stream,+atom,:callable),[iso(false),desc('Run each statement of SQL, calling Closure as call(Closure, Values, Names) for each row, every value as text and NULL as \'(void)\'. Fails if Closure fails, raises what it raises, and raises sqlite_error(Code, Message) for an SQL error.')]).

exec_(Conn, Sql, Cb) :-
	catch(sqlite3_exec(Conn, Sql, Cb, Cb, Err, Rc), error(E, _), throw(error(E, sqlite3_exec/3))),
	setup_call_cleanup(true, exec_message_(Err, Msg), (Err =:= 0 -> true ; sqlite3_free(Err))),
	(	retract(exec_stop_(Cb, Why))
	->	(Why = error(E) -> throw(E) ; fail)
	;	Rc =:= 0
	->	true
	;	throw(error(sqlite_error(Rc, Msg), sqlite3_exec/3))
	).

exec_message_(0, '') :- !.
exec_message_(P, Msg) :-
	'$array_to_pointer'(ptr, [P], B),
	setup_call_cleanup(true, '$pointer_to_array'(ccstr, B, 1, [Msg]), '$free_struct_pointer'(B)).

exec_row_(Closure, Key, N, Vs, Ns, Stop) :-
	(	catch((row_text_(Vs, N, Values), row_text_(Ns, N, Names), call(Closure, Values, Names)), E, true)
	->	(	var(E) -> Stop = 0 ; '$cut_cycles'(E, E1), assertz(exec_stop_(Key, error(E1))), Stop = 1 )
	;	assertz(exec_stop_(Key, failed)), Stop = 1
	).

row_text_(P, N, Atoms) :-
	'$pointer_to_array'(ccstr, P, N, As),
	maplist(row_atom_, As, Atoms).

row_atom_(0, '(void)') :- !.
row_atom_(A, A).

get_col(_, 0, Cols, Cols, Names, Names) :- !.
get_col(Statement, Count, Col, Cols, Name, Names) :-
	Count > 0,			% or a caller's own list that doesn't match walks off column 0
	sqlite_flag('SQLITE_INTEGER', SQLITE_INTEGER),
	sqlite_flag('SQLITE_FLOAT', SQLITE_FLOAT),
	sqlite_flag('SQLITE_TEXT', SQLITE_TEXT),
	sqlite_flag('SQLITE_BLOB', SQLITE_BLOB),
	Count1 is Count - 1,
	sqlite3_column_name(Statement, Count1, NewName),
	sqlite3_column_type(Statement, Count1, Type),
	(	Type =:= SQLITE_INTEGER -> sqlite3_column_int64(Statement, Count1, Value)
	;	Type =:= SQLITE_FLOAT -> sqlite3_column_double(Statement, Count1, Value)
	;	Type =:= SQLITE_TEXT -> sqlite3_column_text(Statement, Count1, Value)
	;	Type =:= SQLITE_BLOB -> sqlite3_column_text(Statement, Count1, Value)
	;	Value = '(void)'
	),
	get_col(Statement, Count1, [Value|Col], Cols, [NewName|Name], Names).

get_row(Statement, Cols, Names) :-
	sqlite3_column_count(Statement, Count),
	get_col(Statement, Count, [], Cols, [], Names).

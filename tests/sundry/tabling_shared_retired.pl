% Another thread's abolish_all_tables/0 retires shared tables, but this one goes on with the answers of one it is
% reading. They stopped where it was, or type_error(table_handle, _) was raised.

:- use_module(library(tabling)).
:- initialization(main).

:- dynamic(made/0).
:- table s/1 as shared.
s(X) :- assertz(made), between(1, 5, X).

other(G) :- current_prolog_flag(threads, true), !, thread_create(G, T), thread_join(T, _).
other(_).

enum(G) :- findall(X, ( s(X), ( X =:= 2 -> other(G) ; true ) ), L), writeq(L), nl.

main :-
	enum(true), enum(abolish_all_tables), enum(true),
	findall(x, made, L), length(L, N), ( N =:= 2 -> true ; current_prolog_flag(threads, false) ), write(made_again), nl.

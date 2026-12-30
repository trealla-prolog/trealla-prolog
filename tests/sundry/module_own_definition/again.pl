:- module(again, [again/1]).
:- use_module(lib, [s_all/1]).
:- use_module(lib).
s(own).
:- use_module(lib).
:- use_module(lib, [s/1 as lib_s]).
:- use_module(lib, [s/1 as lib_s]).

again(L) :- findall(X, s(X), L).
again(L) :- findall(X, lib_s(X), L).
again(L) :- findall(M, ( predicate_property(lib_s(_), P), P = imported_from(M) ), L).
again(M) :- ( predicate_property(s(_), imported_from(M)) -> true ; M = own ).
again(M) :- ( predicate_property(d(_), dynamic) -> M = dynamic ; M = static ).
again(N) :- predicate_property(s(_), number_of_clauses(N)).

% Its own by the name of one it imports under another
:- module(renames, [renames/1]).
:- dynamic(d/1).
:- use_module(lib, [d/1 as lib_d]).
renames(L-M) :- findall(X, d(X), L), findall(X, lib_d(X), M).
renames(P) :- ( predicate_property(d(_), dynamic) -> P = dynamic ; P = static ).
renames(L) :- findall(P, ( predicate_property(d(_), P), \+ P = number_of_clauses(_) ), L).

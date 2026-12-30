% Its own meta_predicate/1 is kept, before the import or after it, and is the library's if it defines none
:- module(meta, [meta/1]).
:- meta_predicate(include(1, ?, ?)).
:- use_module(lib).
:- use_module(library(lists)).
:- meta_predicate(twice(1, ?)).
:- meta_predicate(foldl(3, ?, ?, ?)).

include(G, _, G).
twice(G, G).

meta(X) :- include(foo, [], X).
meta(X) :- twice(foo, X).
meta(L) :- foldl(add, [1,2], 0, L).
meta(M) :- predicate_property(include(_,_,_), meta_predicate(M)).

add(X, Y0, Y) :- Y is Y0+X.

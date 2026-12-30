:- module(lib, [d/1, s/1, t/1, twice/2, d_all/1, s_all/1]).

:- meta_predicate(twice(1, ?)).
:- dynamic(d/1).

d(1). d(2).
s(1). s(2).
t(1). t(2).
twice(G, X) :- call(G, X), call(G, X).
d_all(L) :- findall(X, d(X), L).
s_all(L) :- findall(X, s(X), L).

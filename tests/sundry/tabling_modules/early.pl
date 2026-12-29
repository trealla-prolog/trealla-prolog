:- module(tm_early, []).
:- use_module(library(tabling)).
:- table count/1.
count(1).
count(X) :- count(Y), Y < 4, X is Y+1.
:- table best(_, max).
best(a, 1).
best(a, 3).
best(a, 2).
:- findall(X, count(X), L), writeq(directive(L)), nl.
:- findall(X, best(a, X), L), writeq(directive(L)), nl.
:- initialization((findall(X, count(X), L), writeq(init(L)), nl)).

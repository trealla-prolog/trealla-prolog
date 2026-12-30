:- module(before, [before/1]).

s(own).
last(_, own).

:- use_module(lib).
:- use_module(library(lists), [last/2]).

before(L-Lib) :- findall(X, s(X), L), s_all(Lib).
before(X) :- last([1,2], X).

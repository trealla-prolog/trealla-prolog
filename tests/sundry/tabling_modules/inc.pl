:- module(tm_inc, [change/0]).
:- use_module(library(tabling)).
:- dynamic(e/1).
:- incremental(e/1).
:- table r/1 as incremental.
:- table s(_, max) as incremental.
e(1).
e(2).
r(X) :- e(X).
s(a, X) :- r(X).
change :- assertz(e(4)).

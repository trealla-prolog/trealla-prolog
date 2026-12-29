:- module(tm_named, [q/1]).
:- use_module(library(tabling)).
:- table q/1.
q(1).
q(X) :- q(Y), Y < 3, X is Y+1.

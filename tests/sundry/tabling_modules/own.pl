:- module(tm_own, []).
:- dynamic(user:term_expansion/2).
:- multifile(user:term_expansion/2).
user:term_expansion(second(X), three(user(X))).
user:term_expansion(own_stops(_), []).

term_expansion(first(X), second(own(X))).
term_expansion(twice(X), [first(X), first(X), pair(X, X)]).
term_expansion(one(X), one(own(X))) :- atom(X).

:- table reach/1.
reach(1).
reach(X) :- reach(Y), Y < 3, X is Y+1.
first(a).
second(b).
twice(c).
one(d).
own_stops(e).

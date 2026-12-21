% A dependency of shipped, loaded by its module name.

:- module(helper, [twice/2]).
:- use_module(library(actors/webnodes)).
:- node_code(helper).
:- assertz(user:loaded(helper)).

twice(X, Y) :- Y is 2 * X.

% A dependency of boxed, loaded on D by its module name, on D's list too.

:- module(boxhelp, [triple/2]).
:- use_module(library(actors/webnodes)).
:- node_code(boxhelp).

triple(X, Y) :- Y is 3 * X.

% Loads plain, which may not be sent, so neither may this.

:- module(needs_plain, [n/0]).
:- use_module(library(actors/webnodes)).
:- use_module(plain).
:- node_code(needs_plain).

n :- p.

% Loads cyc_a, which loads this.

:- module(cyc_b, [b/0]).
:- use_module(library(actors/webnodes)).
:- use_module(cyc_a).
:- node_code(cyc_b).

b :- a.

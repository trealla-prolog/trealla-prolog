% Loads cyc_b, which loads this: neither can be sent, as each would have to load first.

:- module(cyc_a, [a/0]).
:- use_module(library(actors/webnodes)).
:- use_module(cyc_b).
:- node_code(cyc_a).

a.

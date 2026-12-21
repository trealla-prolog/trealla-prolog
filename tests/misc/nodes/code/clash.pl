% Node B holds another version of clash, so this one is refused there.

:- module(clash, [v/1]).
:- use_module(library(actors/webnodes)).
:- node_code(clash).

v(a).

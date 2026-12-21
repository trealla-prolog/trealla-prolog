% Node B has a module mine of its own, not node_code/1's, so this one is refused there.

:- module(mine, [m/0]).
:- use_module(library(actors/webnodes)).
:- node_code(mine).

m.

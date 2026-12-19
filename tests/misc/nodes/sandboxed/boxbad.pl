% On D's list, but a clause safe_goal/1 refuses, so D's load of it fails.

:- module(boxbad, [go/1]).
:- use_module(library(actors/webnodes)).
:- node_code(boxbad).

go(_) :- shell(true).

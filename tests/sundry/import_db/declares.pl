% It has a predicate of its own by the name of one it imports, declared after the import or before it

:- module(declares, [declares_clears/0]).
:- use_module(facts).
:- dynamic(fact/1).
:- dynamic(ruled/2).

declares_clears :- retractall(fact(_)), assertz(fact(own)), retractall(fact(_)), retractall(ruled(_,_)).

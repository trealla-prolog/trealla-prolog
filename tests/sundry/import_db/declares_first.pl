:- module(declares_first, [declares_first_clears/0]).
:- dynamic(fact/1).
:- use_module(facts).

declares_first_clears :- retractall(fact(_)), assertz(fact(own)), retractall(fact(_)).

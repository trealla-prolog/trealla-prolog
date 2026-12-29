:- module(tm_hooked, [hk/1]).
:- dynamic(term_expansion/2).
term_expansion((H :- B), (H :- true, B, true)) :- B \= (true, _).
:- table hk/1.
hk(1).
hk(X) :- hk(Y), Y < 3, X is Y+1.

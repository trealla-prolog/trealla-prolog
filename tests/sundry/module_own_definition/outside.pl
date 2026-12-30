% Given a clause by another file
:- module(outside, [outside/1]).
:- use_module(lib).
outside(L) :- findall(X, s(X), L).

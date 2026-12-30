:- module(declared_first, [declared_first/1]).
:- dynamic(d/1).
:- discontiguous(s/1).
:- use_module(lib).

declared_first(L-Lib) :- findall(X, d(X), L), d_all(Lib).
declared_first(L-Lib) :- findall(X, s(X), L), s_all(Lib).
declared_first(L-Lib) :- assertz(d(own)), findall(X, d(X), L), d_all(Lib).

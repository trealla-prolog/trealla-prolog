% Declared, with no clause: it has none, whatever the library's has
:- module(declared, [declared/1]).
:- use_module(lib).
:- dynamic(d/1).
:- multifile(s/1).
:- discontiguous(t/1).

declared(L-Lib) :- findall(X, d(X), L), d_all(Lib).
declared(L-Lib) :- findall(X, s(X), L), s_all(Lib).
declared(L) :- findall(X, t(X), L).
declared(L-Lib) :- assertz(d(own)), findall(X, d(X), L), d_all(Lib).
declared(L-Lib) :- retractall(d(_)), findall(X, d(X), L), d_all(Lib).

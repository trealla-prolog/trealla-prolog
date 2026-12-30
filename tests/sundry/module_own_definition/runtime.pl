% Imported, declared and imported again while running
:- module(runtime, [runtime/1]).
:- use_module(lib, [s_all/1]).

runtime(L) :- catch(findall(X, s(X), L), error(E,_), L = E).
runtime(L) :- use_module(lib), runtime_s(L).
runtime(L) :- dynamic(s/1), runtime_s(L).
runtime(L) :- assertz(s(own)), runtime_s(L).
runtime(L) :- use_module(lib), runtime_s(L).
runtime(L) :- retractall(s(_)), runtime_s(L).
runtime(L) :- s_all(L).

runtime_s(L) :- findall(X, s(X), L).

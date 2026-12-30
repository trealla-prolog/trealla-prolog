:- module(local, [loc/1, loc_reset/0, locs/1]).

:- thread_local(loc/1).

loc_reset :- retractall(loc(_)), assertz(loc(1)), assertz(loc(2)), assertz(loc(3)).

locs(L) :- findall(X, loc(X), L).

:- module(tabled, [memo/1, memo_reset/0, memos/1]).
:- use_module(library(tabling)).

:- dynamic(memo/1).
:- table memo/1.

memo_reset :- retractall(memo(_)), assertz(memo(1)), assertz(memo(2)), assertz(memo(3)), abolish_all_tables.

memos(L) :- abolish_all_tables, findall(X, memo(X), L0), sort(L0, L).

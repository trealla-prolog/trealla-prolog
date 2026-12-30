% Defined after the import, by a clause that is used before it is there, and one of a predicate compiled in line
:- module(after, [after/1]).
:- use_module(lib).
:- use_module(library(lists)).

after(L-Lib) :- findall(X, s(X), L), s_all(Lib).
after(X) :- last([1,2], X).
after(L) :- findall(X, member(X, [1,2]), L).
after(L) :- phrase(sum_list, L).
after(X) :- call(last, [1,2], X).
after(X) :- after:last([1,2], X).
after(X) :- lists:last([1,2], X).
:- after(X), nl, write(before(X)), nl.

s(own).
last(_, own).
member(own, _).
sum_list --> [own].

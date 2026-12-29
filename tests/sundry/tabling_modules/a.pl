:- module(tm_a, [both/1, un/1]).
:- use_module(library(tabling)).
:- use_module(b, []).
:- table p/1, m(_, min), un/1.
p(1).
p(X) :- tm_b:p(Y), Y < 9, X is Y+1.
m(a, 5).
m(a, 3).
both(A-B) :- findall(X, p(X), A0), msort(A0, A), findall(X, tm_b:p(X), B0), msort(B0, B).
un(X) :- arc(X, Y), tnot(un(Y)).
arc(a, b).
arc(b, a).
arc(c, d).

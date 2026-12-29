:- module(tm_b, [ren/1, notren/1, delays/2, own/1, notu/1]).
:- use_module(library(tabling)).
:- use_module(a, [un/1, un/1 as other]).
:- table p/1.
:- table m(_, max).
:- table own/1.
p(5).
p(X) :- tm_a:p(Y), Y < 9, X is Y+2.
m(a, 1).
m(a, 4).
own(X) :- arc(X, Y), tnot(own(Y)).
arc(a, a).
ren(X) :- other(X).
notren(X) :- tnot(other(X)).
delays(D1, D2) :- call_delays(own(a), D1), call_delays(un(a), D2).
notu(X) :- tnot(of_user(X)).

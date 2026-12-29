:- use_module(library(tabling)).
:- dynamic(user:tm_version/1).
:- if(\+ user:tm_version(3)).
:- table p/1.
:- table b(_, max).
:- endif.
:- if(user:tm_version(2)).
f(5).
:- else.
f(9).
:- endif.
p(1).
p(1).
p(X) :- f(X).
b(a, 2).
b(a, X) :- f(X).
b(a, 7).

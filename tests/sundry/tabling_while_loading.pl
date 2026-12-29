% A directive in a module file calling a predicate the file tables, as in SWI-Prolog. The table had no answers, and kept
% none, as its worker was looked for in library(tabling)'s module until the file was read.

:- use_module('tabling_modules/early').
:- use_module(library(tabling)).

:- table here/1.
here(1).
here(X) :- here(Y), Y < 3, X is Y+1.
:- findall(X, here(X), L), writeq(directive(L)), nl.

:- initialization((findall(X, tm_early:count(X), L), writeq(later(L)), nl)).

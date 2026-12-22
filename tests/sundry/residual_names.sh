#!/bin/sh

# Residual goals named a predicate's own variable afresh: X = f(_A), freeze:freeze(_B,true) read as unrelated.
# And a variable of the query bound to one was X = f(_A), A = _A, not X = f(A) as in SWI and Scryer.

TPL=${TPL:-./tpl}

# -f: a ~/.tplrc must not decide which libraries are loaded.

printf '%s\n' 'use_module(library(freeze)).' 'use_module(library(dif)).' 'use_module(library(clpz)).' \
	'assertz((p(X) :- freeze(Y, true), X = f(Y))).' 'assertz((d(X) :- dif(Y, Z), X = h(Y, Z))).' \
	'assertz((g(X) :- freeze(Y, Z = 1), X = f(Y, Z))).' 'assertz((k(X) :- Y #> 3, X = k(Y))).' \
	'assertz((v(X) :- freeze(Y, true), X = Y)).' 'assertz((w(X, Y) :- freeze(Z, true), X = Z, Y = Z)).' \
	'p(X).' 'd(X).' 'g(X).' 'k(X).' 'p(X), p(Y).' 'call_residue_vars(p(X), Vs).' 'p(X), copy_term(X, Y, Gs).' \
	'freeze(V, true), p(X).' 'p(X), X = f(A).' 'v(A).' 'v(A), X = f(A).' 'X = f(A, B), w(A, B).' 'v(_A), X = f(_A).' 'w(_A, B).' \
	'v(A), v(B), dif(A, B).' 'X = [A|X], v(A).' 'v(A), S = [a|A].' | timeout 30 $TPL -q -f 2>&1

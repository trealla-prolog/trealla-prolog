% Legacy builtins SWI still has, which LPTP's SWI adapter needs: assert/1 is assertz/1, putting clauses in the caller's
% module or the one named, and concat_atom/2,3 are atomic_list_concat/2,3. Errors name the predicates they call.

:- initialization(main).

:- use_module(library(lists)).

e(G) :- catch(G, error(E, _), (print(E), nl)).

main :-
	assert(a(1)), assert(a(2)), assert((b(X) :- a(X), X > 1)),
	findall(X, b(X), Xs), print(Xs), nl,
	assert(m:c(3)), m:c(Y), print(Y), nl,
	m:assert(d(4)), m:d(Z), print(Z), nl,
	( catch(d(_), _, fail) -> print(leaked) ; print(not_in_user) ), nl,
	e(assert(_)),
	e(assert(3)),
	e(assert(atom_length(a, 1))),
	( predicate_property(assert(_), meta_predicate(M)) -> print(M) ; print(no_meta) ), nl,
	concat_atom([a, b, 1, 2.5], A1), writeq(A1), nl,
	concat_atom(L, -, 'a-b-c'), writeq(L), nl,
	concat_atom([x, y], ', ', A2), writeq(A2), nl,
	e(concat_atom(_, _)).

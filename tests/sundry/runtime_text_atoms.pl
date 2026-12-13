% An atom made at run time, by atom_chars/2, atom_concat/3, sub_atom/5, read_term/3 or =../2, is text, not an
% interned atom: it still runs as the predicate it names through call/1, once/1, ignore/1, \+/1 and countall/2
% when they are themselves meta-called, names a nonterminal for the DCG translator, and names a library.

:- initialization(main).

foo.
a_rather_longer_predicate_name.

main :-
	atom_chars(A, [f,o,o]),
	atom_concat(fo, o, B),
	term_to_atom(C, foo),
	term_to_atom(D, '\'foo\''),
	atom_chars(L, [a,'_',r,a,t,h,e,r,'_',l,o,n,g,e,r,'_',p,r,e,d,i,c,a,t,e,'_',n,a,m,e]),
	atom_concat(L, '_and_some_more', LL),
	sub_atom(LL, 0, _, 14, S),
	E =.. [A],
	forall(member(Name-G, [chars-A, concat-B, read-C, read_quoted-D, long-L, slice-S, univ-E]), goals(Name, G)),
	atom_chars(U, [n,o,'_',s,u,c,h]),
	check(unknown, catch(call(U), error(existence_error(procedure, P), _), P == no_such/0)),
	check(univ_atom, (T =.. [A], atom(T), T == foo)),
	check(dcg_nonterminal, (term_to_atom(R, '\'abc\' --> [x]'), expand_term(R, Cl), Cl = (H :- _), functor(H, abc, 2))),
	check(dcg_body, (term_to_atom(R2, 'abc --> \'def\', [x]'), expand_term(R2, Cl2), Cl2 = (_ :- (G1, _)), functor(G1, def, 2))),
	check(library_name, (atom_chars(F, [f,r,e,e,z,e]), use_module(library(F)), freeze(X, true), X = 1)).

goals(Name, G) :-
	check(Name-call, call(G)),
	check(Name-once, once(G)),
	check(Name-ignore, (ignore(G), ok_seen)),
	check(Name-not, \+ \+ G),
	check(Name-countall, (countall(G, N), N == 1)).

ok_seen.

check(Name, Goal) :-
	(   \+ \+ catch(Goal, E, (format("~w threw ~q~n", [Name, E]), fail))
	->  format("~w ok~n", [Name])
	;   format("~w FAILED~n", [Name])
	).

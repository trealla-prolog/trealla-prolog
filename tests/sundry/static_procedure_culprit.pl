% A clause a static predicate won't take or give up is reported as Name/Arity, as ISO, Scryer and GNU have it, not as
% the head: a library predicate, a consulted one, a rule's head and a qualified one too. A clause for (:-)/N is refused
% the same way, not reported as out of memory.

:- initialization(main).
:- use_module(library(lists)).

sfoo.
sbar(1).

e(G) :- catch(G, error(E, _), true), ( var(E) -> write(no_error) ; writeq(E) ), nl.

main :-
	e(assertz(append(a, b, c))),
	e(asserta(append(a, b, c))),
	e(assertz(append(a, b, c), _)),
	e(assertz((append(a, b, c) :- true))),
	e(assertz(sfoo)),
	e(assertz(user:sbar(2))),
	e(retract(sbar(1))),
	e(retract((sbar(1) :- true))),
	e(assertz(atom_length(a, b))),
	e(abolish(sbar/1)),
	e(assertz(lists:(append(a, b, c) :- true))),
	e(assertz(((a :- b) :- true))),
	e(asserta(((:- b) :- true))).

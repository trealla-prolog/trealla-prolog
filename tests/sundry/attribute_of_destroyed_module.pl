% The name of an attribute a module declared stayed when destroy_module/1 destroyed the module, and named whichever was
% made in its place. And an atom that is the name of a module, but of no attribute, crashed put_atts/2 and attribute/3.
% Another module that declares the same attribute must keep the values its variables have.

:- initialization(main).
:- use_module(library(atts)).

declare(M, V) :-
	format(atom(T), ":- use_module(library(atts)).~n:- attribute(tint/1).~ncoat(X) :- put_atts(X, tint(~w)).~ncolour(X, V) :- get_atts(X, tint(V)).", [V]),
	load_text(T, [module(M)]).

try(G) :- catch(( G -> writeq(yes) ; writeq(no) ), error(E, _), writeq(E)), nl.

main :-
	in_temporary_module(paint, declare(paint, red), ( coat(X), colour(X, V), writeq(V), nl )),
	try(current_module(paint)),
	try(attribute(_, tint, 1)),
	assertz(other:c(1)),					% made of what paint was
	try(attribute(_, tint, 1)),
	assertz(tint:c(2)), findall(M-N, ( member(M, [other,tint]), M:c(N) ), L), writeq(L), nl,
	dynamic(tint:d/1), try(tint:d(_)),
	in_temporary_module(paint, declare(paint, blue), ( coat(Y), colour(Y, W), writeq(W), nl )),
	declare(first, one), declare(second, two), second:coat(Z), destroy_module(first),
	try(second:colour(Z, _)), second:coat(Z), get_atts(Z, As), writeq(As), nl,
	try(put_atts(_, lists)), try(get_atts(_, lists)), try(attribute(_, lists, 0)).

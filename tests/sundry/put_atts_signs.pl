% -Attr in a list was taken as Attr, so put_atts(X, [-tag(_)]) gave X an empty tag, as library(clpb) did to delete one.
% And + or - of a variable holding the attribute failed, so del_attr/2 did, always. Now as in Scryer, where -Attr also
% goes by name and arity alone.

:- initialization(main).
:- use_module(library(atts)).
:- attribute tag/1, two/2.

all(X) :- ( get_atts(X, L) -> true ; L = none ), print(L), nl.
try(G) :- ( catch(G, error(E, _), (print(E), nl)) -> true ; write(no), nl ).

main :-
	put_atts(X, [tag(1),two(a,b)]), all(X),
	try(( put_atts(X, [-tag(_)]), all(X) )),
	try(( put_atts(X, [+tag(3),-two(_,_)]), all(X) )),
	A = tag(4), try(( put_atts(X, +A), all(X) )),
	B = tag(V), try(( get_atts(X, +B), print(V), nl )),
	try(( get_atts(X, -two(_,_)), write(absent), nl )), try(get_atts(X, -B)),
	try(( put_atts(X, -B), all(X) )),
	put_atts(Y, tag(5)), try(( put_atts(Y, -tag(6)), all(Y) )),
	put_atts(Z, tag(7)), try(put_atts(Z, [])), try(put_atts(Z, _)), try(put_atts(Z, +_)), try(put_atts(Z, nope(1))),
	try(get_atts(Z, tag(8))), all(Z),
	put_attr(W, tag, 1), del_attr(W, tag), try(get_attr(W, tag, _)), all(W), del_attr(W, tag), del_attr(done, tag).

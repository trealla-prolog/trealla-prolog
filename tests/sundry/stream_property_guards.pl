% stream_property/2 read the cell after an atom property passed through a variable, and called strlen or ftello on
% the missing file name, mode or file of a string stream or an engine: each crashed. Unknown properties now raise.

:- initialization(main).

t(G) :- catch((G -> R = yes(G) ; R = no), error(E, _), R = E), writeq(R), nl.

main :-
	current_input(In),
	t((P1 = mode, stream_property(In, P1))),
	t(stream_property(In, foo(_))),
	t(stream_property(_, mode)),
	t(stream_property(_, put(_))),
	t(stream_property(In, input)),
	t(stream_property(In, mode(read))),
	open_string("abc", S),
	t(stream_property(S, file_name(_))),
	t(stream_property(S, mode(_))),
	engine_create(X, member(X, [1, 2]), E),
	t(stream_property(E, mode(_))),
	t(stream_property(E, input)),
	t(stream_property(E, output)),
	t(stream_property(E, position(_))),
	t(stream_property(E, file_name(_))),
	t(stream_property(E, engine(true))),
	engine_destroy(E).

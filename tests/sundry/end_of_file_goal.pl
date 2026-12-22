:- initialization(main).

% end_of_file/0 was listed as a builtin with nothing to run, so calling it, as a goal read past the end of a file may
% be, crashed. It is an unknown procedure, as in SWI and Scryer, and one a program may define.

t(G) :- ( catch(G, error(E, _), true) -> ( nonvar(E) -> writeq(E) ; write(yes) ) ; write(no) ), nl.

main :-
	t(end_of_file), t(call(end_of_file)), t(user:end_of_file), t(findall(x, end_of_file, _)), t((true, end_of_file)),
	t(\+ end_of_file), t(predicate_property(end_of_file, built_in)), t(clause(end_of_file, _)),
	assertz(end_of_file), t(end_of_file), t(retract(end_of_file)), t(end_of_file),
	halt.

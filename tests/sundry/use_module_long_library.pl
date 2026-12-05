% use_module(library(Name)) in loaded text appended the name to a fixed 4K buffer with strcat, so a name
% that long ran off the end of the stack frame (a fortified build aborted). Now it is cut short and not found.

:- initialization(main).

main :-
	length(Cs, 5000), maplist(=(a), Cs), atom_chars(Long, Cs),
	format(string(Text), ":- use_module(library(~w)).~n", [Long]),
	load_text(Text, []),
	writeln(long_name_survived),
	format(string(Text2), ":- use_module(library(~w/~w/~w/~w/~w)).~n", [Long,Long,Long,Long,Long]),
	load_text(Text2, []),
	writeln(long_path_survived).

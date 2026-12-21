% A stray :- endif. took the module's if depth to -1, and :- else. or :- elif. at depth 0 blocked it: either way the
% rest of the file, and any file loaded into the module after, was skipped. An :- if left open did the same to later
% files, and nesting past 256 ran off the arrays. As in SWI each is now reported (on stderr) and the load goes on.

:- initialization(main).

main :-
	consult('conditional_compilation_strays/stray'),
	consult('conditional_compilation_strays/open_if'),
	consult('conditional_compilation_strays/after'),
	forall(member(G, [foo, foo2, foo3, hidden, after_open_if]),
		((catch(G, _, fail) -> writeln(G) ; writeln(no(G))))),
	deep(300).

% 300 nested ifs, the innermost defining deep/0, written to a file and loaded

deep(N) :-
	F = 'conditional_compilation_deep.tmp',
	open(F, write, S),
	forall(between(1, N, _), format(S, ":- if(true).~n", [])),
	format(S, "deep_inside.~n", []),
	forall(between(1, N, _), format(S, ":- endif.~n", [])),
	format(S, "deep_after.~n", []),
	close(S),
	consult(F),
	delete_file(F),
	forall(member(G, [deep_inside, deep_after]), ((catch(G, _, fail) -> writeln(G) ; writeln(no(G))))).

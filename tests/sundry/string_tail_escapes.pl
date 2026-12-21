% A list's chars tail spliced on as a "..." string was escaped only when needs_quoting() said so, which a run of
% symbol chars does not need: [1,\,\] printed as [1|"\\"], one backslash read back, and [1,\,\,\] as [1|"\\\"],
% whose quote ran on. Escaped as any "...", as in Scryer.

:- initialization(main).

w(X) :- write_term(X, [quoted(true), double_quotes(true)]), nl.

main :-
	w([1,\,\]),
	w([1,\,\,\]),
	w([1,a,\,b]),
	w([1,a,'"',b]),
	w([1,a,'\n']),
	w([1,+,-]),
	w([1,a,b]),
	X = [1,\,\], with_output_to(atom(A), write_term(X, [quoted(true), double_quotes(true)])),
	term_to_atom(Y, A), (X == Y -> writeln(reads_back) ; writeln(reads_back_differently)).

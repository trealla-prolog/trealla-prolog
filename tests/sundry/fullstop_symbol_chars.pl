% A full stop straight after symbol characters joined them into one token: portray_clause(+) wrote +.
% and portray_clause(a = '...') wrote a= ...., neither of which reads back. SWI and Scryer write + .
% Without nl(true) the full stop is followed by a space, as in SWI and ECLiPSe, so a. b. reads back where a.b. did not.

:- initialization(main).

main :-
	portray_clause(+),
	portray_clause(a = '...'),
	portray_clause(f(x) - (-)),
	write_term(a = #, [fullstop(true)]), nl,
	write_term('\\', [fullstop(true), nl(true)]),
	portray_clause(a = 'x.'),
	portray_clause(a = "+"),
	with_output_to(string(S), (write_term(a, [fullstop(true)]), write_term(b, [fullstop(true)]))),
	open_string(S, St), read(St, X), read(St, Y), close(St),
	writeq(X/Y), nl.

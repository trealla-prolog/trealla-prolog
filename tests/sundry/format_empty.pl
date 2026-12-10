% format/1,2,3 take [] as "", the empty format, and print nothing, as Scryer and GNU do, where format/1 and the
% atom(A) and like sinks printed the text []. Arguments left over are still an error. library(readutil) loads quietly.

:- initialization(main).

t(Label, Goal, Show) :-
	(   catch(Goal, E, true)
	->  (var(E) -> format("~w: ~q~n", [Label, Show]) ; format("~w: raised ~q~n", [Label, E]))
	;   format("~w: failed~n", [Label])
	).

main :-
	format(""), format([]), format(''), format('[]'),
	format("", []), format([], []), format('', []), format('[]', []),
	format(user_output, "", []), format(user_output, [], []),
	write(nothing_printed), nl,
	t(atom_sink, format(atom(A1), "", []), A1),
	t(atom_sink_nil, format(atom(A2), [], []), A2),
	t(string_sink_nil, format(string(S), [], []), S),
	t(chars_sink_nil, format(chars(Cs), [], []), Cs),
	t(leftover, format("", [x]), _),
	t(leftover_nil, format([], [x]), _),
	t(leftover_sink, format(atom(_), [], [x]), _),
	t(readutil, use_module(library(readutil)), loaded),
	F = 'tmp.fmt_empty',
	setup_call_cleanup(open(F, write, W), write(W, 'one\ntwo\n'), close(W)),
	t(readutil_qualified, setup_call_cleanup(open(F, read, R), readutil:read_line_to_codes(R, L), close(R)), L),
	delete_file(F).

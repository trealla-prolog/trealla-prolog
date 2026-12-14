:- initialization(main).

t(Label, Goal) :-
	(   catch(Goal, E, true)
	->  (var(E) -> format("~w: ok~n", [Label]) ; format("~w: raised ~q~n", [Label, E]))
	;   format("~w: failed~n", [Label])
	).

main :-
	t(star_format1, format("~*d")),
	t(star_empty, format("~*d", [])),
	t(star_short, format("~d~*d", [1])),
	t(star_sink, format(atom(_), "~*d", [])),
	t(bad_W_opt, format("~W", [a, [bogus]])).

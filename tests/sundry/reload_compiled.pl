% The predicates of a file loaded again are compiled again

:- initialization(main).

load :- consult('tests/sundry/reload_compiled/rules').

show :-
	with_output_to(string(S), '$xlisting'(rc2_size/2)),
	( sub_string(S, _, _, _, '$jump') -> write(compiled) ; write(not_compiled) ), nl,
	findall(X-Y, ( member(X, [1,2]), rc2_size(X, Y) ), L), print(L), nl.

main :- load, show, load, show, load, show, unload_file('tests/sundry/reload_compiled/rules'), load, show.

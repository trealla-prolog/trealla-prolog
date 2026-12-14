% stream_property/2 called in a module other than user raised permission_error(access, private_procedure,
% '$stream_property'/2): its facts went into the calling module, where that predicate isn't dynamic.

:- initialization(main).

main :-
	atomic_list_concat([
		':- module(sp, [out/1, modes/1, after_close/1]).',
		'out(S) :- stream_property(S, alias(user_output)).',
		'modes(Ms) :- findall(A-M, (member(A, [user_input, user_output]), stream_property(S, alias(A)), stream_property(S, mode(M))), Ms).',
		'after_close(N) :-',
		'    open(\'stream_property_module.tmp\', write, S, [alias(sp_tmp)]),',
		'    (stream_property(S, alias(sp_tmp)) -> true ; throw(no_alias)),',
		'    close(S),',
		'    delete_file(\'stream_property_module.tmp\'),',
		'    findall(x, stream_property(_, alias(sp_tmp)), Xs),',
		'    length(Xs, N).'
	], '\n', Text),
	atom_string(Text, Str),
	load_text(Str, []),
	stream_property(U, alias(user_output)),
	(sp:out(S), S == U -> R1 = same ; R1 = differs),
	format("user_output in a module: ~w~n", [R1]),
	sp:modes(Ms),
	format("modes in a module: ~w~n", [Ms]),
	(sp:out(S2), S2 == U -> R3 = same ; R3 = differs),
	format("again: ~w~n", [R3]),
	sp:after_close(N),
	format("closed stream's alias: ~d~n", [N]),
	(stream_property(U2, alias(user_output)), U2 == U -> R5 = same ; R5 = differs),
	format("user after: ~w~n", [R5]),
	(catch(sp:stream_property(_, alias(user_error)), _, fail) -> R6 = found ; R6 = none),
	format("qualified call: ~w~n", [R6]),
	(current_predicate(sp:'$stream_property'/2) -> R7 = yes ; R7 = no),
	format("facts in the module: ~w~n", [R7]).

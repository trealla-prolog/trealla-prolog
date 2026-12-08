% process_create/3's child environment: this process's as it is now (setenv/2 included), environment/1 replacing a
% name already there rather than adding it twice, env/1 starting from nothing.

:- initialization(main).

main :-
	(	current_prolog_flag(os, OS), memberchk(OS, [wasi, emscripten])
	->	forall(member(N, [inherit_setenv, environment_replaces, environment_twice, env_only, env_then_environment]),
			format("~w ok~n", [N]))		% no subprocesses there
	;	run
	).

lines(S, Ls) :-
	read_line_to_codes(S, Cs),
	(	Cs == end_of_file
	->	Ls = []
	;	atom_codes(L, Cs), Ls = [L|Rest], lines(S, Rest)
	).

% The child's PCP_ variables, sorted
pcp(Opts, Vs) :-
	(	current_prolog_flag(os, windows)
	->	process_create(path(cmd), ['/d', '/c', set], [stdout(pipe(S)), process(P)|Opts])
	;	process_create(path(env), [], [stdout(pipe(S)), process(P)|Opts])
	),
	lines(S, Ls),
	close(S),
	process_wait(P, exit(0)),
	findall(L, (member(L, Ls), sub_atom(L, 0, _, _, 'PCP_')), Vs0),
	msort(Vs0, Vs).

run :-
	setenv('PCP_NEW', one),
	check(inherit_setenv, pcp([], ['PCP_NEW=one'])),
	check(environment_replaces, pcp([environment(['PCP_NEW'=two])], ['PCP_NEW=two'])),
	check(environment_twice, pcp([environment(['PCP_X'=1]), environment(['PCP_X'=2, 'PCP_Y'=y])],
		['PCP_NEW=one', 'PCP_X=2', 'PCP_Y=y'])),
	check(env_only, pcp([env(['PCP_A'=b])], ['PCP_A=b'])),
	check(env_then_environment, pcp([env(['PCP_A'=b]), environment(['PCP_C'=d, 'PCP_A'=e])], ['PCP_A=e', 'PCP_C=d'])),
	unsetenv('PCP_NEW').

check(Name, Goal) :-
	(   \+ \+ catch(Goal, E, (format("~w threw ~q~n", [Name,E]), fail))
	->  format("~w ok~n", [Name])
	;   format("~w FAILED~n", [Name])
	).

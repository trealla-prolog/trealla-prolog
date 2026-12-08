% process_create/3 with path(Exe), as SWI: Exe is looked up in this process's PATH (on Windows with PATHEXT too) and
% the child started by that full name. Not found is existence_error(source_sink, path(Exe)); SWI also gives that for a
% non-atom Exe, where this gives type_error(atom, Exe).

:- initialization(main).

main :-
	(	current_prolog_flag(os, OS), memberchk(OS, [wasi, emscripten])
	->	forall(member(N, [found, full_name, path_list, parent_path, missing, unbound, not_atom, other_compound]),
			format("~w ok~n", [N]))		% no subprocesses there
	;	run
	).

win :- current_prolog_flag(os, windows).

lines(S, Ls) :-
	read_line_to_codes(S, Cs),
	(	Cs == end_of_file
	->	Ls = []
	;	atom_codes(L, Cs), Ls = [L|Rest], lines(S, Rest)
	).

out(Exe, Args, Opts, Ls) :-
	process_create(Exe, Args, [stdout(pipe(S)), process(P)|Opts]),
	lines(S, Ls),
	close(S),
	process_wait(P, exit(0)).

run :-
	(win -> Sh = path(cmd), Echo = ['/d', '/c', 'echo hello'] ; Sh = path(sh), Echo = ['-c', 'echo hello']),
	check(found, out(Sh, Echo, [], [hello])),
	(	win
	->	format("full_name ok~npath_list ok~nparent_path ok~n", [])
	;	% $0 is the name the child was started by
		check(full_name, (out(path(sh), ['-c', 'echo $0'], [], [N1]), sub_atom(N1, 0, 1, _, '/'), atom_concat(_, '/sh', N1))),
		% a missing directory is skipped, and a trailing / not doubled
		getenv('PATH', Old),
		setenv('PATH', '/no_such_dir_pcp:/bin/'),
		check(path_list, out(path(sh), ['-c', 'echo $0'], [], ['/bin/sh'])),
		setenv('PATH', Old),
		% looked up in our PATH, not the one given to the child
		check(parent_path, out(path(sh), ['-c', 'echo $PATH'], [environment(['PATH'='/no_such_dir_pcp'])], ['/no_such_dir_pcp']))
	),
	check(missing, catch(process_create(path(no_such_program_pcp), [], []),
		error(existence_error(source_sink, path(no_such_program_pcp)), _), true)),
	check(unbound, catch(process_create(path(_), [], []), error(instantiation_error, _), true)),
	check(not_atom, catch(process_create(path(1), [], []), error(type_error(atom, 1), _), true)),
	check(other_compound, catch(process_create(foo(sh), [], []), error(type_error(atom, foo(sh)), _), true)).

check(Name, Goal) :-
	(   \+ \+ catch(Goal, E, (format("~w threw ~q~n", [Name,E]), fail))
	->  format("~w ok~n", [Name])
	;   format("~w FAILED~n", [Name])
	).

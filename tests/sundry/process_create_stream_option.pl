% process_create/3's stdin/stdout/stderr(stream(S)) used S's slot unchecked: an unknown stream, stream with no
% argument or a variable crashed. A string stream, or one opened the other way, has no file for the child either.

:- initialization(main).

cases([stdin(stream(nosuch)), stdin(stream), stdin(stream(_)), stdout(stream(nosuch)), stderr(stream(a, b)),
	stdin(string), stdout(read), stdin(write)]).

expected([existence_error(stream, nosuch), domain_error(process_create_option, stdin(stream)), instantiation_error,
	existence_error(stream, nosuch), domain_error(process_create_option, stderr(stream(a, b))),
	permission_error(input, stream), permission_error(output, stream), permission_error(input, stream)]).

main :-
	cases(Cs), expected(Es),
	(	current_prolog_flag(os, OS), memberchk(OS, [wasi, emscripten, windows])
	->	forall(member(E, Es), (writeq(E), nl))		% no subprocesses, or another implementation
	;	open_string("abc", SS),
		open('process_create_stream_option.tmp', write, W),
		open('process_create_stream_option.tmp', read, R),
		forall(member(C0, Cs), (stream_case(C0, SS, R, W, C), run(C))),
		close(R), close(W), delete_file('process_create_stream_option.tmp')
	).

stream_case(stdin(string), SS, _, _, stdin(stream(SS))) :- !.
stream_case(stdout(read), _, R, _, stdout(stream(R))) :- !.
stream_case(stdin(write), _, _, W, stdin(stream(W))) :- !.
stream_case(C, _, _, _, C).

run(C) :-
	catch((process_create(path(true), [], [C]), E = none), error(E0, _), E = E0),
	(E = permission_error(A, B, _) -> E1 = permission_error(A, B) ; E1 = E),
	writeq(E1), nl.

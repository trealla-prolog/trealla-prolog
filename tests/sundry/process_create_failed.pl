% A process_create/3 that failed left the pipes it had made open, as did a pipe asked for twice. And with standard
% output and error given each other's stream both went to the same one, as the second was the first by then.

:- initialization(main).

main :-
	(	current_prolog_flag(os, OS), memberchk(OS, [wasi, emscripten, windows])
	->	forall(member(E, [system_error-0,domain_error-0,domain_error-0,domain_error-0,domain_error-0,err]), ( writeq(E), nl ))
	;	failed([stdin(pipe(_)), stdout(pipe(_)), stderr(pipe(_))], R0),
		( R0 == none-3 -> R = system_error-0 ; R = R0 ),		% on OpenBSD and under qemu posix_spawn() can't tell
		writeq(R), nl,
		forall(options(Os), ( failed(Os, D), writeq(D), nl )), swapped
	).

options([stdin(pipe(_)), nosuch(option)]).
options([stdin(pipe(_)), stdout(pipe(_, [type(nosuch)]))]).
options([stdin(pipe(_)), stdin(pipe(_))]).
options([stdout(pipe(_)), stdout(pipe(nosuch))]).

% There is no such program

failed(Os, F-D) :-
	open_streams(N0),
	catch((process_create('/no/such/program', [], [process(_)|Os]), E = none), error(E0, _), E = E0),
	open_streams(N), D is N-N0, functor(E, F, _).

open_streams(N) :- findall(S, stream_property(S, mode(_)), L), length(L, N).

% Only what the child writes to its standard error comes out on standard output

swapped :-
	process_create(path(sh), ['-c','echo out; echo err >&2'], [stdout(stream(user_error)), stderr(stream(user_output)), process(P)]),
	process_wait(P, _).

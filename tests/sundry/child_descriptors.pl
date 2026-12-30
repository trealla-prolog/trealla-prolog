% A program that is started has just the three standard descriptors. It had every file, socket and pipe open here too, so
% a port stayed taken, or a command's input open, until it ended.

:- initialization(main).

main :-
	(	current_prolog_flag(os, OS), memberchk(OS, [wasi, emscripten, windows])
	->	expected(L), forall(member(X, L), (writeq(X), nl))		% no subprocesses, or no sh
	;	F = 'tmp_child_descriptors.txt',
		Ways = [process_create,shell,popen],
		findall(W-N, ( member(W, Ways), held(W, N) ), Before),		% what started us can have left some open
		open(F, write, A), open(F, append, B), open(F, update, C), open(F, read, D),
		'$server'('127.0.0.1:0', S, []),
		popen('cat > /dev/null', write, P, []),
		process_create(path(cat), [], [stdin(pipe(In)), process(Pid)]),
		forall(member(W, Ways), ( held(W, N), ( memberchk(W-N, Before) -> R = same ; R = N ), writeq(W-R), nl )),
		maplist(close, [A,B,C,D,S,P,In]), process_wait(Pid, St), writeq(St), nl, delete_file(F)
	).

expected([process_create-same, shell-same, popen-same, exit(0)]).

% Which of 3 to 9 a child has, as sh takes a single digit

held(Way, L) :-
	Sh = 'printf n; for n in 3 4 5 6 7 8 9; do (eval ": <&$n") 2>/dev/null && printf $n; done; echo .',
	T = 'tmp_child_held.txt',
	held(Way, Sh, T),
	open(T, read, S), read(S, L), close(S), delete_file(T).

held(process_create, Sh, T) :-
	open(T, write, S), process_create(path(sh), ['-c',Sh], [stdout(stream(S)), process(P)]), process_wait(P, _), close(S).
held(shell, Sh, T) :- format(atom(C), "(~w) > ~w", [Sh,T]), shell(C).
held(popen, Sh, T) :- format(atom(C), "(~w) > ~w", [Sh,T]), popen(C, write, S, []), close(S).

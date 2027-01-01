% A quad with inputs/1 always used the file tmp.quads-input, so two runs at once in one folder spoiled each other's,
% and a file of that name was lost. Now each run has its own, and leaves any file there as it was.

:- use_module(library(quads)).

:- initialization(main).

?- get_char(C).
   inputs("a"), C = a.

?- get_char(C), get_char(D).
   inputs("bc"), C = b, D = c.

?- read(X).
   inputs("foo(1)."), peeks("\n"), X = foo(1).

name(Name) :-
	pid(P),
	member(End, ["", "-~d-0", "-~d-1"]),
	( End == "" -> Args = [] ; Args = [P] ),
	format(atom(A), End, Args),
	atom_concat('tmp.quads-input', A, Name).

keep(Name) :- open(Name, write, S), writeq(S, mine(Name)), write(S, '.'), nl(S), close(S).

same(Name) :- catch(( open(Name, read, S), read(S, T), close(S), T == mine(Name) ), _, fail).

left(Names) :-
	pid(P),
	format(atom(A), "tmp.quads-input-~d", [P]),
	directory_files('.', Fs),
	findall(F, (member(F0, Fs), atomic_list_concat([F0], F), sub_atom(F, 0, _, _, A)), Names).

main :-
	findall(N, name(N), Ns),
	forall(member(N, Ns), keep(N)),
	run_quads,
	(	forall(member(N, Ns), same(N)) -> writeq(kept) ; writeq(lost) ), nl,
	left(Left), length(Left, Len), writeq(Len), nl,
	forall(member(N, Ns), catch(delete_file(N), _, true)).

% Where a clause starts, as source_info/2 has it: a newline escaped in quotes wasn't counted, and in a library, which is
% read from memory, one after a comment was counted twice and so was each one the tokenizer looked past.

quoted(X) :-
	X = 'one \
two'.
after(1).

starts(PI, Ls) :-
	source_info(PI, L),
	findall(N, member([_, lines(N, _)], L), Ls).

line(S, 1, Cs) :- !, getline(S, Cs).
line(S, N, Cs) :- getline(S, _), N1 is N-1, line(S, N1, Cs).

% Each clause's line in the library's source begins with its name

in_place(M, Name/A) :-
	M:source_info(Name/A, L),
	atomic_list_concat(['library/', M, '.pl'], F),
	atom_chars(Name, Ns),
	forall(member([_, lines(N, _)], L), (
		setup_call_cleanup(open(F, read, S), line(S, N, Cs), close(S)),
		append(Ns, _, Cs)
	)).

main :-
	starts(quoted/1, Q), write(Q), nl,
	starts(after/1, A), write(A), nl,
	forall(member(M-PIs, [lists-[memberchk/2, append/3, foldl/6, transpose/2], assoc-[put_assoc/4, get_assoc/3], ugraphs-[top_sort/2]]), (
		use_module(library(M)),
		forall(member(PI, PIs), (in_place(M, PI) -> true ; write(wrong(M, PI)), nl))
	)),
	write(done), nl.

:- initialization(main).

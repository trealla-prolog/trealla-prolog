% nb_setarg/3 copied a bigint value without holding it, so once backtracking
% freed the original the term read freed memory. Over a compound argument it
% wrote one cell where the compound had several, leaving a corrupt term.
% Any atomic value is taken: a string is held as a bigint is, and a slice of an
% mmap(Ls) file, which has no count to hold, gets characters of its own.

:- initialization(main).

big_kept(N) :- functor(N, n, 1), ( between(1, 3, _), X is 2^100+1, nb_setarg(1, N, X), fail ; true ), _ is 3^90*7.
big_replaced(N) :- functor(N, n, 1), X is 2^100, nb_setarg(1, N, X), Y is 2^99, nb_setarg(1, N, Y), _ is 2^98.
small_over_big(N) :- functor(N, n, 1), X is 2^100, nb_setarg(1, N, X), nb_setarg(1, N, 7).
compound_arg(R) :- N = f(g(1), 2), arg(1, N, G), catch(nb_setarg(1, N, 5), error(E, _), true), R = N-G-E.
var_arg(R) :- functor(N, f, 2), N = f(g(1), 2), arg(1, N, G), nb_setarg(1, N, 5), R = N-G.
kept(V0, N) :- functor(N, n, 1), ( between(1, 3, _), copy_term(V0, V), nb_setarg(1, N, V), fail ; true ).
atom_kept(N) :- kept(hello, N).
float_kept(N) :- kept(1.5, N).
string_kept(N-L) :- kept("a string long enough to need a buffer of its own", N), arg(1, N, S), length(S, L).
string_replaced(N) :- functor(N, n, 1), nb_setarg(1, N, "first string that is quite long, really"), nb_setarg(1, N, "second, also long enough"), junk.
slice_kept(N) :-
	File = 'tmp.nbsetarg',
	open(File, write, W), write(W, 'abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz'), close(W),
	functor(N, n, 1),
	( open(File, read, S, [mmap(M)]), sub_string(M, 3, 10, _, SS), nb_setarg(1, N, SS), close(S), fail ; true ),
	junk,
	delete_file(File).
compound_value(E) :- catch(nb_setarg(1, f(a), g(x)), error(E, _), true).
var_value(E) :- catch(nb_setarg(1, f(a), _), error(E, _), true).
junk :- forall(between(1, 3000, I), format(atom(_), "junk ~w", [I])).

main :-
	forall(
		member(T, [big_kept, big_replaced, small_over_big, compound_arg, var_arg, atom_kept, float_kept, string_kept,
			string_replaced, slice_kept, compound_value, var_value]),
		(	call(T, R),
			writeq(T-R), nl
		)
	).

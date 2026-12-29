% atom_chars/2 made its atom a slice of a mapped file, with no NUL after it, so where an atom's text is read up to one the
% rest of the file came too: T =.. [A,1] made a functor of it all, and clauses keyed by the same atom were lost. And the
% bytes of a binary file, which are characters, were taken for UTF-8.

:- dynamic(p/2).
:- dynamic(t/2).
:- op(700, xfx, abc).

:- initialization(main).

abc(1).
p(abc, 1).
p(abc, 2).
p(abd, 3).

first(Bs, Opts, X) :-
	File = 'tmp.mapped_atoms',
	open(File, write, S, [type(binary)]), forall(member(B, Bs), put_byte(S, B)), close(S),
	open(File, read, R, [mmap(X0)|Opts]), copy_term(X0, X), close(R), delete_file(File).

t(A, univ) :- T =.. [A,1], T == abc(1).
t(A, functor) :- functor(T, A, 1), T = abc(1).
t(A, call) :- call(A, 1).
t(A, current_op) :- current_op(700, _, A).
t(A, setval) :- nb_setval(A, 7), nb_getval(abc, 7).
t(A, clauses) :- findall(X, p(A, X), [1,2]).
t(A, index) :- forall(between(1, 60, I), assertz(p(I, I))), findall(X, p(A, X), [1,2]).

main :-
	atom_codes('abc,def', Cs), first(Cs, [], X), split_string(X, ",", "", [S|_]), atom_chars(A, S),
	forall(clause(t(_, N), _), ( write(N), ( catch(t(A, N), _, fail) -> write(' ok') ; write(' wrong') ), nl )),
	first([0xe9,0'a], [type(binary)], Y), atom_chars(B, Y), ( B == 'éa' -> write(bytes) ; write(wrong(B)) ), nl.

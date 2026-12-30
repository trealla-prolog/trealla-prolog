% A list of files called as a goal went on to the next after one that isn't there threw, though the error had been caught
% and the rest of the list could have gone with what it unwound: part of a mapped file crashed tpl. It stops there.

file(F, G) :- open(F, write, S), format(S, ":- ~q.~n", [G]), close(S).

mapped(T) :-
	open('tmp.cle_m', write, S, [type(binary)]), forall(member(B, [0'q, 0'n, 0xC3, 0xA9]), put_byte(S, B)), close(S),
	open('tmp.cle_m', read, S2, [type(binary), mmap(T)]), close(S2), delete_file('tmp.cle_m').

t(G) :- catch(G, error(E, _), true) -> ( nonvar(E) -> print(E) ; write(yes) ), nl ; write(no), nl.
one(N) :- mapped(T), G =.. [N, T, true, true], t(G).

:- file('tmp.cle_a.pl', (write(loaded_a), nl)), file('tmp.cle_b.pl', (write(loaded_b), nl)).
:- ['tmp.cle_a', 'tmp.cle_no', 'tmp.cle_b'].
:- t(['tmp.cle_a', ['tmp.cle_no', 'tmp.cle_b'], 'tmp.cle_b']).
:- t(['tmp.cle_a', ['tmp.cle_b']]).
:- forall(member(N, [if, reset]), one(N)).
:- delete_file('tmp.cle_a.pl'), delete_file('tmp.cle_b.pl').

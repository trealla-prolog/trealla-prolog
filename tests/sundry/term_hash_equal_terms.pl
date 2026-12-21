% term_hash/2 hashed a term's written form, where a packed code or char list prints unlike its unpacked equal, so
% [97,98,99] from atom_codes/2 and as written hashed differently. A term with variables got a hash from their
% printed names; as in SWI it now has none.

:- initialization(main).

same(A, B) :- term_hash(A, H1), term_hash(B, H2), (H1 == H2 -> R = same ; R = differ), writeq(R), nl.

main :-
	atom_codes(abc, Cs), same(Cs, [97,98,99]),
	atom_chars(abc, Ch), same(Ch, [a,b,c]),
	same(f(Cs, x), f([97,98,99], x)),
	same(g("abc"), g([a,b,c])),
	same('a b', 'a b'),
	same(f('a b'), f('a b')),
	same(f(1), f('1')),
	term_hash(f(_), H3), (var(H3) -> writeln(unbound) ; writeln(bound)),
	term_hash([a|_], H4), (var(H4) -> writeln(unbound) ; writeln(bound)),
	term_hash(f(a), H5), (integer(H5) -> writeln(integer) ; writeln(not_integer)).

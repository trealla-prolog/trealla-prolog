% alias/2 keeps an integer handle in a stream slot, where fp would be, so stream_property/2's enumeration took the
% slot for an open file and crashed reading its position.

:- initialization(main).

main :-
	alias(1, zz_handle),
	findall(S-P, stream_property(S, P), L), (L = [_|_] -> writeln(enumerated) ; writeln(none)),
	(stream_property(S1, alias(user_input)) -> writeq(S1) ; write(no_user_input)), nl,
	(stream_property(_, alias(zz_handle)) -> writeln(alias_slot_listed) ; writeln(alias_slot_skipped)),
	alias(H, zz_handle), writeq(H), nl.

% put_code/1,2 and put_char/1,2 wrote the strlen() of the encoded character, so a NUL wrote nothing, and a code past
% Unicode wrote nothing either; a code past 32 bits was cut to them, so 4294967393 wrote a. Codes past U+10FFFF are a
% representation error, as for char_code/2.

:- initialization(main).

t(G) :- catch((with_output_to(codes(Cs), G), R = Cs), error(E, _), R = E), writeq(R), nl.

main :-
	t(put_code(0)),
	t((put_code(97), put_code(0), put_code(98))),
	t(put_char('\x0\')),
	t(put_code(user_output, 0)),
	t(put_char(user_output, '\x0\')),
	t(put_code(4294967393)),
	t(put_code(1114112)),
	t(put_code(user_output, 1114112)),
	t(put_code(10000000000000000000000)),
	t(put_code(1114111)),
	t(put_code(-1)).

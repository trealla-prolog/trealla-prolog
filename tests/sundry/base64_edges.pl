:- initialization(main).

check_enc(Plain) :-
	base64(Plain, Enc, []),
	writeq(enc(Plain, Enc)), nl.

check_dec(B64) :-
	base64(Plain, B64, []),
	string_codes(Plain, Cs),
	writeq(dec(B64, Cs)), nl.

check_bad(B64) :-
	( base64(_, B64, []) -> R = succeeded ; R = failed ),
	writeq(bad(B64, R)), nl.

check_chk(Plain, B64) :-
	( base64(Plain, B64, []) -> R = yes ; R = no ),
	writeq(chk(Plain, B64, R)), nl.

check_err(Name, B64) :-
	catch((base64(_, B64, []), R = no_error), error(R, _), true),
	writeq(err(Name, R)), nl.

main :-
	check_enc(''),
	check_enc(a),
	check_enc(ab),
	check_enc(abc),
	check_dec(''),
	check_dec('YQ=='),
	check_dec('AA=='),
	check_dec('YQBi'),
	string_codes(Nul, [97,0,98]),
	base64(Nul, Enc, []),
	writeq(round_enc(Enc)), nl,
	base64(Back, Enc, []),
	string_codes(Back, BackCs),
	writeq(round_dec(BackCs)), nl,
	check_dec([0'Y,0'Q,0'B,0'i]),
	check_dec(['Y','Q',=,=]),
	check_bad('Y'),
	check_bad('YWJjZ'),
	check_bad([0'Y]),
	check_err(partial, [0'Y|_]),
	check_err(non_char, [0'Y,foo]),
	check_enc(""),
	check_enc([h,i]),
	check_enc([0'h,0'i]),
	check_chk(a, 'YQ=='),
	check_chk(a, "YQ=="),
	check_chk(a, [0'Y,0'Q,0'=,0'=]),
	check_chk(a, 'YQ'),
	check_chk([h,i], 'aGk='),
	base64(abc, [C|_], []),
	writeq(partial_enc(C)), nl,
	check_dec('YQ==YQ=='),
	check_dec('YQ==YWI='),
	check_dec('YQ= ='),
	check_bad('YQ==Y'),
	check_bad('YQ=Y'),
	check_bad('Y=Q='),
	check_bad('YQ==='),
	check_bad('='),
	check_bad('YWJj=YQ=='),
	L = [0'Y|L],
	catch(base64(_, L, []), error(type_error(T1, _), _), true),
	writeq(cyclic_dec(T1)), nl,
	catch(base64(L, _, []), error(type_error(T2, _), _), true),
	writeq(cyclic_enc(T2)), nl,
	catch(base64(a, L, []), error(type_error(T3, _), _), true),
	writeq(cyclic_chk(T3)), nl,
	halt.

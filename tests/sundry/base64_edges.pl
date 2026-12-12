:- initialization(main).

check_enc(Plain) :-
	base64(Plain, Enc, []),
	writeq(enc(Plain, Enc)), nl.

check_dec(B64) :-
	base64(Plain, B64, []),
	string_codes(Plain, Cs),
	writeq(dec(B64, Cs)), nl.

check_lone(B64) :-
	( base64(_, B64, []) -> R = succeeded ; R = failed ),
	writeq(lone(B64, R)), nl.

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
	check_lone('Y'),
	check_lone('YWJjZ'),
	check_lone([0'Y]),
	check_err(partial, [0'Y|_]),
	check_err(non_char, [0'Y,foo]),
	halt.

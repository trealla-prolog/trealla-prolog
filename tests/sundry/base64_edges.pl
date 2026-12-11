:- initialization(main).

check_enc(Plain) :-
	base64(Plain, Enc, []),
	writeq(enc(Plain, Enc)), nl.

check_dec(B64) :-
	base64(Plain, B64, []),
	string_codes(Plain, Cs),
	writeq(dec(B64, Cs)), nl.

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
	halt.

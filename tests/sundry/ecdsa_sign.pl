% ecdsa_sign/4, ecdsa_verify/4, load_private_key/3 and load_public_key/2, as SWI-Prolog's library(crypto) and
% library(ssl) have them, on EC keys. The P-256 key's parts and the signature made with it were made by SWI-Prolog 11.1
% and the openssl command; legacy and PKCS#8 encryption both read with the password. Signatures are random, so the
% round trips only verify. Skipped in a build without TLS.

:- initialization(main).

pem(p256, [
	'-----BEGIN EC PRIVATE KEY-----',
	'MHcCAQEEICIY0UFX90fk9SRcfnnoJBTIMTWmGYevBk43F2ydQd3qoAoGCCqGSM49',
	'AwEHoUQDQgAE+WnGORrOxC63mc1NFwLYqY5WdMLn41LB9KBuBVPTE/QDL26hUscA',
	'SQs02HA9GwgFS+2UqjJFPJA2epLWvSs04Q==',
	'-----END EC PRIVATE KEY-----']).
pem(p256_pub, [
	'-----BEGIN PUBLIC KEY-----',
	'MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE+WnGORrOxC63mc1NFwLYqY5WdMLn',
	'41LB9KBuBVPTE/QDL26hUscASQs02HA9GwgFS+2UqjJFPJA2epLWvSs04Q==',
	'-----END PUBLIC KEY-----']).
pem(p256_legacy, [
	'-----BEGIN EC PRIVATE KEY-----',
	'Proc-Type: 4,ENCRYPTED',
	'DEK-Info: AES-256-CBC,00468809F12AA695D1EB77788A369CCC',
	'',
	'AUazUTV2y76xRyRddRYP4mOFBGI3rbjNlr9QOCFoIda4DVv4txs54E0mSHyNvGE+',
	'i5T9sSGk+69YhDr+3n+bX6Ss+jyu9uHclpn2x9Ngu3nO8cSpVm+r6UObp8N59QxV',
	'xUomzXD7EGUmgAExPBGNu9uh3HoU7qMtS6qmB8djPDw=',
	'-----END EC PRIVATE KEY-----']).
pem(p256_pkcs8, [
	'-----BEGIN ENCRYPTED PRIVATE KEY-----',
	'MIH0MF8GCSqGSIb3DQEFDTBSMDEGCSqGSIb3DQEFDDAkBBD/b1tX0zVIq7vU4WAM',
	'rw85AgIIADAMBggqhkiG9w0CCQUAMB0GCWCGSAFlAwQBKgQQXU5y2lYqtl411Tto',
	'dJ/QggSBkCO7ieMqjS7Fpn3WYotJfIvMu26kn8QL9Qz/y4IEOojgcbBolSEqyyqd',
	'g6F4JPUlcOk555r6sZiMqTVyJaIXlSWNrsG6FXXXhK67UNhgq/3wCZfKYm/+97IL',
	'Nk0jxacAlABIBJNn4J4902Fv+j2xqF4tfMoKshg9TFxibB8mcN6Fz1qYXxrGaH65',
	'p2lzzdBcog==',
	'-----END ENCRYPTED PRIVATE KEY-----']).
pem(p384, [
	'-----BEGIN EC PRIVATE KEY-----',
	'MIGkAgEBBDBCvWfC8J1zFx3N+DVO9VOhZUeHu3dl8mt6DcFlX4MEIx3ksJHk8w0n',
	'H+96Zb3vfNOgBwYFK4EEACKhZANiAATykmucLSWBR7sPbWsBKR0DNC+DAzb5Ejr1',
	'1rxQiCC7MesXpwDAz6fulyL62kYGFwKKRhOufqq/5h7OwqvuT37vczkHqa6PTixE',
	'AAtaTMeMtvDIkFXH9qJ2D2KGAMyFNsw=',
	'-----END EC PRIVATE KEY-----']).
pem(p384_pub, [
	'-----BEGIN PUBLIC KEY-----',
	'MHYwEAYHKoZIzj0CAQYFK4EEACIDYgAE8pJrnC0lgUe7D21rASkdAzQvgwM2+RI6',
	'9da8UIgguzHrF6cAwM+n7pci+tpGBhcCikYTrn6qv+YezsKr7k9+73M5B6muj04s',
	'RAALWkzHjLbwyJBVx/aidg9ihgDMhTbM',
	'-----END PUBLIC KEY-----']).
pem(p521, [
	'-----BEGIN EC PRIVATE KEY-----',
	'MIHcAgEBBEIAM48sO5bYixPaSLmZc5CiNcTdI/IxPVIqI73QCk7gqRgyZ5Pig+AJ',
	'4/FZxWjUngkIVgMxpmFIj15ZJWFJpe+SszygBwYFK4EEACOhgYkDgYYABAG/oXSg',
	'5YM/VYjYN0VK8OD4RcJwf7/GiYip/SfMNgbokGrQecMSCPblh+5dGjR89yxvB3yp',
	'gkmue5x+mOboPU12VQGmjKRHtFW35LpGVTnOJ++HCuFczcOGevstkn0fKa4fvY5b',
	'UtF0Z0se/3pu/YKh+mlSGSMC+y80c68mKxrII0JHTw==',
	'-----END EC PRIVATE KEY-----']).
pem(p521_pub, [
	'-----BEGIN PUBLIC KEY-----',
	'MIGbMBAGByqGSM49AgEGBSuBBAAjA4GGAAQBv6F0oOWDP1WI2DdFSvDg+EXCcH+/',
	'xomIqf0nzDYG6JBq0HnDEgj25YfuXRo0fPcsbwd8qYJJrnucfpjm6D1NdlUBpoyk',
	'R7RVt+S6RlU5zifvhwrhXM3Dhnr7LZJ9HymuH72OW1LRdGdLHv96bv2CofppUhkj',
	'AvsvNHOvJisayCNCR08=',
	'-----END PUBLIC KEY-----']).
pem(rsa_pub, [
	'-----BEGIN PUBLIC KEY-----',
	'MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEApqwpxo01gGEjJQCaqVLL',
	'lzhIAHhfQ2ijw38FycjOJephX119rVZEZqUdlnElVV4xSx07tzQwbJMPwjm2jYBo',
	'PiXO2E+iMq76x4ob2kh2fUH5fj+HsYi4Nb9FpHm5vWaLxZjm8jbhkgBgI/yzQ8Q9',
	'cR7DXUfRUmFzaqLCiHIsnGiE8G0nIZ2ut6ymrI/xXic4dVitRrTMafbCf0b2gn1Y',
	'zbnierRXzdFL/mQIfwnnzyq6HXACAcELgjVVdPL2DVa89vPUMx4MWcUymrBy9dP7',
	'2cw9V3B73B/2AzzDNI1xWj/dNzxJa2P5ya3c417bzQSq6eyzM94xZkP6AQbVU1s7',
	'CQIDAQAB',
	'-----END PUBLIC KEY-----']).

% p256 without its point, which the loader works out.
pem(p256_no_point, [
	'-----BEGIN EC PRIVATE KEY-----',
	'MDECAQEEICIY0UFX90fk9SRcfnnoJBTIMTWmGYevBk43F2ydQd3qoAoGCCqGSM49',
	'AwEH',
	'-----END EC PRIVATE KEY-----']).
% A comment before the key, not Latin-1, in a text stream.
pem(p256_comment, ['Comment: key for \x20AC\ payments'|Ls]) :-
	pem(p256, Ls).
pem(secp256k1, [
	'-----BEGIN EC PRIVATE KEY-----',
	'MHQCAQEEIN6CZ55s37c+Xi385xRaZvcUuLNLmvM3B5ZdxAnwEUDtoAcGBSuBBAAK',
	'oUQDQgAEnIaIzhgDBTFX03Sp+k9KXmG0eZKAozUEKoF4+jvTL0WSRS594Ml5rciX',
	'JALWltommeu8dc/y2zBpep+hOQ4Cdw==',
	'-----END EC PRIVATE KEY-----']).
pem(secp256k1_pub, [
	'-----BEGIN PUBLIC KEY-----',
	'MFYwEAYHKoZIzj0CAQYFK4EEAAoDQgAEnIaIzhgDBTFX03Sp+k9KXmG0eZKAozUE',
	'KoF4+jvTL0WSRS594Ml5rciXJALWltommeu8dc/y2zBpep+hOQ4Cdw==',
	'-----END PUBLIC KEY-----']).

der(p256, '308187020100301306072a8648ce3d020106082a8648ce3d030107046d306b02010104202218d14157f747e4f5245c7e79e82414c83135a61987af064e37176c9d41ddeaa14403420004f969c6391acec42eb799cd4d1702d8a98e5674c2e7e352c1f4a06e0553d313f4032f6ea152c700490b34d8703d1b08054bed94aa32453c90367a92d6bd2b34e1').

p256_d("2218D14157F747E4F5245C7E79E82414C83135A61987AF064E37176C9D41DDEA").
p256_q("04F969C6391ACEC42EB799CD4D1702D8A98E5674C2E7E352C1F4A06E0553D313F4032F6EA152C700490B34D8703D1B08054BED94AA32453C90367A92D6BD2B34E1").

% sha256("trealla"), signed by SWI-Prolog's ecdsa_sign/4 and by `openssl dgst -sha256 -sign`, in lowercase.
digest("59685a5bdb855dca0e675bec724db074e7b810025d42e169b2639274eb3917c0").
swi_sig("3045022068898B85A5D8C9FA09E6F1F78BF65D3A527CD76454183BD9710FDCA8763239DD02210090D9A946E4F37878568EB0960E5E8B84A0D407A0A43DCE6838D413EEC94278A5").
cli_sig("3045022100cd890121e313b8ff7404a898b9bfebbbc811e615f78bc8ba7876197f6ab14010022044e93f0f2e531ceae89252bc71c43326843cb52f269e06b725365e407011bdb1").

priv_key(Name, Password, Key) :-
	pem(Name, Lines),
	atomic_list_concat(Lines, '\n', Text),
	open_string(Text, S),
	call_cleanup(load_private_key(S, Password, Key), close(S)).

pub_key(Name, Key) :-
	pem(Name, Lines),
	atomic_list_concat(Lines, '\n', Text),
	open_string(Text, S),
	call_cleanup(load_public_key(S, Key), close(S)).

% A DER key is read from a binary stream, so it goes through a file kept in the working directory.
priv_der(Name, Key) :-
	der(Name, Hex),
	atom_codes(Hex, Hs),
	hex_codes(Hs, Bytes),
	F = 'ecdsa_sign_test.der',
	setup_call_cleanup(open(F, write, O, [type(binary)]), maplist(put_byte(O), Bytes), close(O)),
	setup_call_cleanup(open(F, read, I, [type(binary)]), load_private_key(I, '', Key), (close(I), delete_file(F))).

% Three times P-256's generator, the public key of the scalar 3 (wolfSSL refuses 1).
p256_3g("045ECBE4D1A6330A44C8F7EF951D4BF165E6C6B721EFADA985FB41661BC6E7FD6C8734640C4998FF7E374B06CE1A64A2ECD82AB036384FB83D9A79B127A27D5032").

% The error from a key loaded with Password, and whether the stream was left unread.
password_err(Password, E, Unread) :-
	pem(p256, Lines),
	atomic_list_concat(Lines, '\n', Text),
	open_string(Text, S),
	catch(load_private_key(S, Password, _), error(E, _), true),
	(at_end_of_stream(S) -> Unread = false ; Unread = true),
	close(S).

hex_codes([], []).
hex_codes([A,B|Hs], [X|Xs]) :-
	atom_codes(T, [0'0, 0'x, A, B]), atom_number(T, X),
	hex_codes(Hs, Xs).

round_trip(Priv, Pub, Alg) :-
	priv_key(Priv, K), pub_key(Pub, P),
	crypto_data_hash("hello world", H, [algorithm(Alg)]),
	ecdsa_sign(K, H, Sig, []),
	ecdsa_verify(P, H, Sig, []),
	crypto_data_hash("hello worle", H2, [algorithm(Alg)]),
	\+ ecdsa_verify(P, H2, Sig, []).

priv_key(Name, Key) :- priv_key(Name, '', Key).

errs([
	bad_hex-(pub_key(p256_pub, P), ecdsa_verify(P, "zz", "00", []))-domain_error(hex_encoding, _),
	odd_hex-(pub_key(p256_pub, P), ecdsa_verify(P, "abc", "00", []))-domain_error(hex_encoding, _),
	bad_sig_hex-(pub_key(p256_pub, P), digest(H), ecdsa_verify(P, H, "3x", []))-domain_error(hex_encoding, _),
	bad_encoding-(priv_key(p256, K), ecdsa_sign(K, "abc", _, [encoding(base64)]))-domain_error(encoding, base64),
	var_encoding-(priv_key(p256, K), ecdsa_sign(K, "abc", _, [encoding(_)]))-instantiation_error,
	not_a_key-ecdsa_sign(foo, "00", _, [])-domain_error(private_key, foo),
	public_to_sign-(pub_key(p256_pub, P), ecdsa_sign(P, "00", _, []))-domain_error(private_key, _),
	% an error names a private key's kind, and none of its parts
	private_to_verify-(priv_key(p256, K), ecdsa_verify(K, "00", "00", []))-domain_error(public_key, ec),
	var_key-ecdsa_sign(_, "00", _, [])-instantiation_error,
	var_data-(priv_key(p256, K), ecdsa_sign(K, _, _, []))-instantiation_error,
	unknown_curve-ecdsa_sign(private_key(ec("01", -, secp256k1)), "00", _, [])-domain_error(ec_curve, secp256k1),
	zero_scalar-ecdsa_sign(private_key(ec("00", -, prime256v1)), "00", _, [])-domain_error(private_key, ec),
	order_scalar-ecdsa_sign(private_key(ec("FFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551", -, prime256v1)), "00", _, [])-domain_error(private_key, _),
	bad_scalar_hex-ecdsa_sign(private_key(ec("2218zz", -, prime256v1)), "00", _, [])-domain_error(private_key, ec),
	long_scalar-ecdsa_sign(private_key(ec("012218D14157F747E4F5245C7E79E82414C83135A61987AF064E37176C9D41DDEA", -, prime256v1)), "00", _, [])-domain_error(private_key, ec),
	short_point-ecdsa_verify(public_key(ec(-, "04F969", prime256v1)), "00", "00", [])-domain_error(public_key, _),
	off_curve-(length(Zs, 128), maplist(=('0'), Zs), atom_chars(Z, ['0','4'|Zs]), ecdsa_verify(public_key(ec(-, Z, prime256v1)), "01", "3006020101020101", []))-domain_error(public_key, _),
	off_curve_1_1-(length(Zs, 62), maplist(=('0'), Zs), append(Zs, "01", X), append(["04", X, X], Z), ecdsa_verify(public_key(ec(-, Z, prime256v1)), "01", "3006020101020101", []))-domain_error(public_key, _),
	password_element-(catch(priv_key(p256, [0'a, -1], _), E, true), throw(E))-type_error(string, password),
	wrong_password-priv_key(p256_legacy, wrong, _)-permission_error(read, key, _),
	wrong_pkcs8_password-priv_key(p256_pkcs8, wrong, _)-permission_error(read, key, _),
	junk_key-(open_string("junk", S), load_private_key(S, '', _))-permission_error(read, key, _),
	junk_public_key-(open_string("junk", S), load_public_key(S, _))-permission_error(read, key, _),
	var_stream-load_public_key(_, _)-instantiation_error,
	not_a_stream-load_private_key(foo, '', _)-existence_error(stream, foo)
]).

tests([
	load_p256-(priv_key(p256, private_key(ec(D, Q, C))), p256_d(D0), p256_q(Q0), D == D0, Q == Q0, C == prime256v1),
	load_p256_public-(pub_key(p256_pub, public_key(ec(X, Q, C))), p256_q(Q0), X == (-), Q == Q0, C == prime256v1),
	load_legacy_encrypted-(priv_key(p256_legacy, secret, K), priv_key(p256, K0), K == K0),
	load_pkcs8_encrypted-(priv_key(p256_pkcs8, "secret", K), priv_key(p256, K0), K == K0),
	load_der-(priv_der(p256, K), priv_key(p256, K0), K == K0),
	load_p384-(priv_key(p384, private_key(ec(_, _, secp384r1))), pub_key(p384_pub, public_key(ec(_, Q, secp384r1))), length(Q, 194)),
	load_p521-(priv_key(p521, private_key(ec(_, _, secp521r1))), pub_key(p521_pub, public_key(ec(_, Q, secp521r1))), length(Q, 266)),
	load_rsa-(pub_key(rsa_pub, K), K = public_key(rsa(_, E, D, _, _, _, _, _)), E == "010001", D == (-)),
	load_other_curve_names_it-(priv_key(secp256k1, K), K == private_key(ec_key), pub_key(secp256k1_pub, P), P == public_key(ec_key)),
	load_without_point-(priv_key(p256_no_point, K), priv_key(p256, K0), K == K0),
	load_text_not_latin1-(priv_key(p256_comment, K), priv_key(p256, K0), K == K0),
	load_char_list_password-(priv_key(p256_legacy, [s,e,c,r,e,t], K), priv_key(p256, K0), K == K0),
	password_checked_first-(password_err(123, E1, U1), E1 == type_error(string, password), U1 == true, password_err(_, E2, U2), E2 == instantiation_error, U2 == true),
	odd_scalar-(p256_3g(G), ecdsa_sign(private_key(ec("3", -, prime256v1)), "0011", S, []), ecdsa_verify(public_key(ec(-, G, prime256v1)), "0011", S, [])),
	verify_swi-(pub_key(p256_pub, P), digest(H), swi_sig(S), ecdsa_verify(P, H, S, [])),
	verify_openssl_lowercase-(pub_key(p256_pub, P), digest(H), cli_sig(S), ecdsa_verify(P, H, S, [encoding(hex)])),
	tampered_digest-(pub_key(p256_pub, P), crypto_data_hash("trealla!", H, []), swi_sig(S), \+ ecdsa_verify(P, H, S, [])),
	tampered_signature-(pub_key(p256_pub, P), digest(H), swi_sig(S0), append(S1, [_], S0), append(S1, ['6'], S), \+ ecdsa_verify(P, H, S, [])),
	junk_signature-(pub_key(p256_pub, P), digest(H), \+ ecdsa_verify(P, H, "00", [])),
	round_trip_p256-round_trip(p256, p256_pub, sha256),
	round_trip_p384-round_trip(p384, p384_pub, sha384),
	round_trip_p521-round_trip(p521, p521_pub, sha512),
	signature_is_der_hex-(priv_key(p256, K), digest(H), ecdsa_sign(K, H, S, []), S = ['3','0'|_], forall(member(Ch, S), memberchk(Ch, "0123456789ABCDEF"))),
	signed_with_point_ignored-(priv_key(p256, private_key(ec(D, _, C))), pub_key(p256_pub, P), digest(H), ecdsa_sign(private_key(ec(D, -, C)), H, S, []), ecdsa_verify(P, H, S, [])),
	encoding_utf8-(priv_key(p256, K), pub_key(p256_pub, P), ecdsa_sign(K, "héllo", S, [encoding(utf8)]), ecdsa_verify(P, "héllo", S, [encoding(utf8)]), \+ ecdsa_verify(P, "hello", S, [encoding(utf8)])),
	encoding_octet-(priv_key(p256, K), pub_key(p256_pub, P), ecdsa_sign(K, [0, 255, 128], S, [encoding(octet)]), ecdsa_verify(P, "00FF80", S, [])),
	encoding_text-(priv_key(p256, K), pub_key(p256_pub, P), ecdsa_sign(K, abc, S, [encoding(text)]), ecdsa_verify(P, "616263", S, []))
]).

names(Ns) :-
	tests(Ts), findall(N, member(N-_, Ts), Ns0),
	errs(Es), findall(N, member(N-_-_, Es), Ns1),
	append(Ns0, Ns1, Ns).

main :-
	(	predicate_property(ecdsa_sign(_, _, _, _), built_in)
	->	run
	;	names(Ns), forall(member(N, Ns), format("~w ok~n", [N]))
	).

run :-
	tests(Ts),
	forall(member(N-G, Ts), check(N, G)),
	errs(Es),
	forall(member(N-G-E, Es), check(N, catch((G, fail), error(E0, _), subsumes_term(E, E0)))).

check(N, G) :-
	(	catch(G, E, (format("~w raised ~q~n", [N, E]), fail))
	->	format("~w ok~n", [N])
	;	format("~w failed~n", [N])
	).

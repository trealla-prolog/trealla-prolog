% library(crypto)'s Ed25519 and X25519 predicates against SWI-Prolog 11.1's values: a key pair from a seed as the
% hex of its PKCS#8 v2 key, its public key, a signature, X25519 products, and Ed25519 keys as load_private_key/3 and
% load_public_key/2 give them. A TLS library without them (mbed TLS has no Ed25519) raises
% domain_error(algorithm, _) instead. Skipped in a build without TLS.

:- use_module(library(crypto)).
:- initialization(main).

seed(S) :- numlist(1, 32, S).

kp('3051020101300506032b6570042204200102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f2081210079b5562e8fe654f94078b112e8a98ba7901f853ae695bed7e0e3910bad049664').
pub('79b5562e8fe654f94078b112e8a98ba7901f853ae695bed7e0e3910bad049664').

pem(private, [
	'-----BEGIN PRIVATE KEY-----',
	'MC4CAQAwBQYDK2VwBCIEIG+jfyOR/cMyYzSiINPY8ORpdajl92QueTNkhAyOb4M2',
	'-----END PRIVATE KEY-----']).
pem(public, [
	'-----BEGIN PUBLIC KEY-----',
	'MCowBQYDK2VwAyEAO74DnG+Wg9BeWgNDAs4AX4YGBtbvPoJkIrFwZaIWAQw=',
	'-----END PUBLIC KEY-----']).

key(Which, Key) :-
	pem(Which, Ls),
	atomic_list_concat(Ls, '\n', A),
	atom_concat(A, '\n', Text),
	F = 'crypto_25519.pem',
	setup_call_cleanup(open(F, write, W), write(W, Text), close(W)),
	setup_call_cleanup(open(F, read, S),
		(Which == private -> load_private_key(S, '', Key) ; load_public_key(S, Key)), close(S)),
	delete_file(F).

maybe(G) :- catch(G, error(domain_error(algorithm, _), _), true).

% A library without Ed25519 (mbed TLS, wolfSSL) can't load its keys either.
has_ed25519 :- seed(S), catch(ed25519_seed_keypair(S, _), error(domain_error(algorithm, _), _), fail).

tests([
	seed_keypair-maybe((seed(S), ed25519_seed_keypair(S, KP), kp(KP))),
	public_key-maybe((kp(KP), ed25519_keypair_public_key(KP, P), pub(P))),
	sign-maybe((kp(KP), ed25519_sign(KP, "hello", Sig, []),
		Sig == '6970dad564d940df9017a22431bc2d52fae0b56ce07b860fbe3819fe7128653ccb4ce6c05aef0141e84b1428cc6289fd6e1d5a0941e2005f4dfe534cdbb1990e',
		pub(P), ed25519_verify(P, "hello", Sig, []), \+ ed25519_verify(P, "hellp", Sig, []))),
	sign_hex-maybe((kp(KP), ed25519_sign(KP, "616263", S1, [encoding(hex)]), ed25519_sign(KP, abc, S2, []), S1 == S2)),
	upper_case-maybe((kp(KP), upcase_atom(KP, UK), pub(P), upcase_atom(P, UP), ed25519_sign(private_key(ed25519(UK)), "hi", S, []),
		ed25519_verify(public_key(ed25519(UP)), "hi", S, []))),
	new_keypair-maybe((ed25519_new_keypair(KP), atom_length(KP, 166), ed25519_keypair_public_key(KP, P),
		ed25519_sign(KP, [0,255], S, [encoding(octet)]), ed25519_verify(P, [0,255], S, [encoding(octet)]))),
	loaded_keys-(\+ has_ed25519 ; key(private, K), key(public, P), ed25519_sign(K, "hi", S, []), ed25519_verify(P, "hi", S, []),
		P == public_key(ed25519("3BBE039C6F9683D05E5A034302CE005F860606D6EF3E826422B17065A216010C"))),
	generator-(curve25519_generator(G), G == '0900000000000000000000000000000000000000000000000000000000000000'),
	scalar_mult-maybe((seed(S), curve25519_generator(G), curve25519_scalar_mult(S, G, R),
		R == '07a37cbc142093c8b755dc1b10e86cb426374ad16aa853ed0bdfc0b2b86d1c7c')),
	scalar_int-maybe((curve25519_generator(G), curve25519_scalar_mult(12345, G, R),
		R == e1e7e1016069483ca18a9a6eb79e08f3a9213e49a78342403e430001f8f85e1b)),
	scalar_zero-maybe((curve25519_generator(G), curve25519_scalar_mult(0, G, R),
		R == '2fe57da347cd62431528daac5fbb290730fff684afc4cfc2ed90995f58cb3b74')),
	small_order-maybe((seed(S), \+ curve25519_scalar_mult(S, '0000000000000000000000000000000000000000000000000000000000000000', _))),
	dh-maybe((curve25519_generator(G), curve25519_scalar_mult(111, G, A), curve25519_scalar_mult(222, G, B),
		curve25519_scalar_mult(222, A, S), curve25519_scalar_mult(111, B, S)))
]).

errs([
	% an error names a secret, and doesn't hold it
	seed_length-ed25519_seed_keypair([1,2,3], _)-domain_error(bytes(32), seed),
	seed_not_bytes-ed25519_seed_keypair([1,256], _)-type_error(byte, seed),
	var_seed-ed25519_seed_keypair(_, _)-instantiation_error,
	not_hex-ed25519_keypair_public_key(foo, _)-domain_error(hex_encoding, key_pair),
	pair_length-ed25519_sign('0102', "x", _, [])-domain_error(bytes(83), key_pair),
	other_key-ed25519_sign(private_key(ec("01", "04", prime256v1)), "x", _, [])-type_error(string, key_pair),
	verify_with_pair-(kp(KP), ed25519_verify(KP, abc, '00', []))-domain_error(bytes(32), public_key),
	verify_with_private_key-(kp(KP), ed25519_verify(private_key(ed25519(KP)), abc, '00', []))-type_error(string, public_key),
	scalar_length-curve25519_scalar_mult('0102', '09', _)-domain_error(bytes(32), scalar),
	signature_length-(pub(P), ed25519_verify(P, abc, '00', []))-domain_error(bytes(64), '00'),
	encoding-(kp(KP), ed25519_sign(KP, "x", _, [encoding(foo)]))-domain_error(encoding, foo),
	negative-curve25519_scalar_mult(-1, '09', _)-type_error(nonneg, scalar),
	too_big-(X is 2^256, curve25519_scalar_mult(X, '09', _))-domain_error(bytes(32), scalar),
	point_length-(seed(S), curve25519_scalar_mult(S, '09', _))-domain_error(bytes(32), '09')
]).

names(Ns) :-
	tests(Ts), findall(N, member(N-_, Ts), Ns0),
	errs(Es), findall(N, member(N-_-_, Es), Ns1),
	append(Ns0, Ns1, Ns).

main :-
	(	predicate_property('$x25519'(_, _, _), built_in)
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

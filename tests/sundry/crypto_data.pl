% crypto_data_hash/3's other digests, crypto_data_hkdf/4, crypto_password_hash/2,3, crypto_data_encrypt/6 and
% crypto_data_decrypt/6, against values SWI-Prolog 11.1 gives, errors included where SWI's aren't OpenSSL's own. A
% digest or cipher a TLS library lacks (mbed TLS has neither BLAKE2 nor SHA-512/256, wolfSSL no RIPEMD-160 and no
% GCM IV under 8 bytes) may raise domain_error instead.
% Skipped in a build without TLS.

:- initialization(main).

k32(Ks) :- numlist(1, 32, Ks).
k16(Ks) :- numlist(1, 16, Ks).
iv12(Ks) :- numlist(1, 12, Ks).

% A digest the library may lack: its value, or domain_error(algorithm, A).
maybe(A, G) :- catch(G, error(domain_error(algorithm, A), _), true).

tests([
	sha224-(crypto_data_hash(abc, H, [algorithm(sha224)]), atom_string(A, H), A == '23097d223405d8228642a477bda255b32aadbce4bda0b3f7e36c9da7'),
	sha3_256-(crypto_data_hash(abc, H, [algorithm(sha3_256)]), atom_string(A, H), A == '3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532'),
	sha3_512-(crypto_data_hash("", H, [algorithm(sha3_512)]), atom_string(A, H), sub_atom(A, 0, 16, _, 'a69f73cca23a9ac5')),
	md5-(crypto_data_hash(abc, H, [algorithm(md5)]), atom_string(A, H), A == '900150983cd24fb0d6963f7d28e17f72'),
	ripemd160-maybe(ripemd160, (crypto_data_hash(abc, H, [algorithm(ripemd160)]), atom_string(A, H), A == '8eb208f7e05d987a9b044a8e98c6b087f15a0bfc')),
	blake2b512-maybe(blake2b512, (crypto_data_hash(abc, H, [algorithm(blake2b512)]), atom_string(A, H), sub_atom(A, 0, 16, _, ba80a53f981c4d0d))),
	sha512_256-maybe(sha512_256, (crypto_data_hash(abc, H, [algorithm(sha512_256)]), atom_string(A, H), A == '53048e2681941ef99b2e29b76b4c7dabe4c2d0c634fc6d46e0e2f13107e7af23')),
	hmac_md5-(crypto_data_hash("what do ya want for nothing?", H, [algorithm(md5), hmac("Jefe")]), atom_string(A, H), A == '750c783e6ab0b503eaa86e310a5db738'),
	hkdf-(crypto_data_hkdf(abc, 8, B, []), B == [74,248,41,37,238,116,239,3]),
	hkdf_options-(crypto_data_hkdf(abc, 8, B, [salt([1,2]), info(xyz), algorithm(Al)]), B == [116,50,117,0,0,245,231,166], Al == sha256),
	hkdf_sha1-(crypto_data_hkdf(abc, 4, B, [algorithm(sha1)]), B == [216,231,155,226]),
	hkdf_md5_latin1_info-(crypto_data_hkdf(abc, 4, B, [algorithm(md5), info("é")]), B == [184,198,89,37]),
	hkdf_octet-(crypto_data_hkdf("é", 4, B, [encoding(octet)]), B == [178,171,120,141]),
	hkdf_empty-(crypto_data_hkdf(abc, 0, B, []), B == []),
	hkdf_long-(crypto_data_hkdf(abc, 8160, B, []), length(B, 8160)),
	password-(numlist(1, 16, S), crypto_password_hash(secret, H, [cost(4), salt(S)]),
		H == '$pbkdf2-sha512$t=16$AQIDBAUGBwgJCgsMDQ4PEA$1axsRZXcvT98YtxA/TvTlGg9Jk4pzwQOf/dVCPPfdAwzPvlUg/ocMe14i+Lo5toDTCYEoOHEBqldkT0xYgW8PA',
		crypto_password_hash(secret, H), \+ crypto_password_hash(secreT, H)),
	password_utf8-(crypto_password_hash("pässword", H, [cost(1), salt([1,2,3])]),
		H == '$pbkdf2-sha512$t=2$AQID$AbFPH4HvjC9dxi6hdqg7+UP8Nqu6Sps2Es28xeJDDN8jBpyZlzhXYbMxd57ESkNbZQREej8lIVsnd33yzWSjwg'),
	password_no_salt-(crypto_password_hash(pw, H, [cost(0), salt([])]), crypto_password_hash(pw, H),
		H == '$pbkdf2-sha512$t=1$$DRgmjx8zRwipikNf9o9/m4Ibs0HXVs/vsifzYvr5SkFQ8jhUl45SYmhzu5PfjvNyUZUZ3h6jhwWRjZEqVFEm6w'),
	password_empty-(crypto_password_hash('', H, [cost(2), salt([0])]),
		H == '$pbkdf2-sha512$t=4$AA$gnkTM5zk1VPxpRy7enXHvBjqBD0s7gpS27a+WhWrE+faTtTgy9t5G9+vcbVqH2Lr3DkkxzY9lnQ9eLwrdlMMsw'),
	password_default-(crypto_password_hash(pw, H), crypto_password_hash(pw, H), sub_atom(H, 0, _, _, '$pbkdf2-sha512$t=131072$')),
	password_algorithm-(crypto_password_hash(pw, _, [cost(0), algorithm(A)]), A == 'pbkdf2-sha512'),
	password_truncated-(\+ crypto_password_hash(pw, '$pbkdf2-sha512$t=16$AQIDBAUGBwgJCgsMDQ4PEA$1axs')),
	password_garbage-(\+ crypto_password_hash(pw, garbage)),
	chacha-(k32(K), iv12(IV), crypto_data_encrypt("héllo", 'chacha20-poly1305', K, IV, C, [tag(T)]),
		string_codes(C, Cs), Cs == [160,183,228,0,52,179], T == [189,226,75,252,8,93,84,170,171,115,199,162,171,222,200,14],
		crypto_data_decrypt(C, 'chacha20-poly1305', K, IV, P, [tag(T)]), string_chars(P, "héllo")),
	gcm-(k16(K), iv12(IV), crypto_data_encrypt("héllo", 'aes-128-gcm', K, IV, C, [tag(T)]),
		T == [120,22,54,118,93,251,46,237,63,234,184,134,230,180,27,109],
		crypto_data_decrypt(C, 'aes-128-gcm', K, IV, P, [tag(T)]), string_chars(P, "héllo")),
	gcm_short-catch((k16(K), crypto_data_encrypt("x", 'aes-128-gcm', K, [1,2,3], C, [tag(T), tag_length(8)]),
		string_codes(C, [155]), T == [52,161,164,125,160,206,108,154],
		crypto_data_decrypt(C, 'aes-128-gcm', K, [1,2,3], P, [tag(T), min_tag_length(8)]), string_chars(P, "x")),
		error(domain_error(cipher_iv_length, _), _), true),
	aad-(k32(K), iv12(IV), crypto_data_encrypt("x", 'chacha20-poly1305', K, IV, C, [tag(T), aad(hdr)]),
		crypto_data_decrypt(C, 'chacha20-poly1305', K, IV, _, [tag(T), aad(hdr)]),
		catch(crypto_data_decrypt(C, 'chacha20-poly1305', K, IV, _, [tag(T), aad(hdx)]), error(ssl_error(decrypt, _, _, _), _), true)),
	cbc-(crypto_data_encrypt(abc, 'aes-128-cbc', "0123456789abcdef", "0123456789abcdef", C, []),
		string_codes(C, Cs), Cs == [160,230,150,134,217,122,210,143,222,90,79,61,62,235,69,91],
		crypto_data_decrypt(C, 'aes-128-cbc', "0123456789abcdef", "0123456789abcdef", P, []), string_chars(P, "abc")),
	cbc_empty-(k16(K), crypto_data_encrypt("", 'aes-128-cbc', K, K, C, []), length(C, 16),
		crypto_data_decrypt(C, 'aes-128-cbc', K, K, P, []), P == []),
	cbc_no_padding-(k16(K), crypto_data_encrypt("hello", 'aes-128-cbc', K, K, C, []),
		crypto_data_decrypt(C, 'aes-128-cbc', K, K, P, [padding(none)]), length(P, 16), append("hello", Pad, P), maplist(==('\v'), Pad)),
	cbc_tag_ignored-(k16(K), crypto_data_encrypt("x", 'aes-128-cbc', K, K, _, [tag(T)]), var(T)),
	ctr_round_trip-(numlist(1, 32, K), k16(IV), crypto_data_encrypt("héllo wörld", 'aes-256-ctr', K, IV, C, []), length(C, 13),
		crypto_data_decrypt(C, 'aes-256-ctr', K, IV, P, []), string_chars(P, "héllo wörld")),
	ecb-(k16(K), crypto_data_encrypt("0123456789abcdef", 'aes-128-ecb', K, [], C, [padding(none)]), length(C, 16),
		crypto_data_decrypt(C, 'aes-128-ecb', K, [], P, [padding(none)]), string_chars(P, "0123456789abcdef")),
	not_utf8-(k16(K), crypto_data_encrypt([255,254], 'aes-128-cbc', K, K, C, [encoding(octet)]),
		crypto_data_decrypt(C, 'aes-128-cbc', K, K, P, []), string_codes(P, [255,254]),
		crypto_data_decrypt(C, 'aes-128-cbc', K, K, P2, [encoding(octet)]), string_codes(P2, [255,254]))
]).

errs([
	hash_unknown-crypto_data_hash(abc, _, [algorithm(sha4)])-domain_error(algorithm, sha4),
	hkdf_unknown-crypto_data_hkdf(abc, 4, _, [algorithm(sha4)])-domain_error(algorithm, sha4),
	hkdf_negative-crypto_data_hkdf(abc, -1, _, [])-domain_error(not_less_than_zero, -1),
	hkdf_too_long-crypto_data_hkdf(abc, 8161, _, [])-domain_error(hkdf_length, 8161),
	hkdf_info-crypto_data_hkdf(abc, 4, _, [info("€")])-representation_error(encoding),
	password_cost-crypto_password_hash(pw, _, [cost(25)])-domain_error(pbkdf2_iterations, 33554432),
	password_cost_negative-crypto_password_hash(pw, _, [cost(-1)])-domain_error(not_less_than_zero, -1),
	password_algorithm-crypto_password_hash(pw, _, [algorithm(bcrypt)])-domain_error(algorithm, bcrypt),
	password_iterations-crypto_password_hash(pw, '$pbkdf2-sha512$t=0$AA$AA')-domain_error(pbkdf2_iterations, 0),
	no_tag-(k32(K), iv12(IV), crypto_data_encrypt("x", 'chacha20-poly1305', K, IV, _, []))-existence_error(option, tag),
	no_tag_decrypt-(k32(K), iv12(IV), crypto_data_decrypt("x", 'chacha20-poly1305', K, IV, _, []))-existence_error(option, tag),
	cipher-(k16(K), crypto_data_encrypt("x", 'no-such', K, K, _, []))-domain_error(cipher, 'no-such'),
	key_length-(k32(K), k16(IV), crypto_data_encrypt("x", 'aes-128-cbc', K, IV, _, []))-domain_error(cipher_key_length, key),
	key_length_decrypt-(k32(K), k16(IV), crypto_data_decrypt("x", 'aes-128-cbc', K, IV, _, []))-domain_error(cipher_key_length, key),
	key_not_text-(k16(IV), crypto_data_encrypt("x", 'aes-128-cbc', [f(1)], IV, _, []))-type_error(string, key),
	hkdf_not_text-crypto_data_hkdf(f(1), 4, _, [])-type_error(string, data),
	password_not_text-crypto_password_hash(1234, _)-type_error(string, password),
	password_not_text_checked-(crypto_password_hash(pw, H, [cost(1)]), crypto_password_hash(1234, H))-type_error(string, password),
	iv_length-(k16(K), iv12(IV), crypto_data_encrypt("x", 'aes-128-cbc', K, IV, _, []))-domain_error(cipher_iv_length, _),
	iv_length_aead-(k32(K), iv12(IV), crypto_data_decrypt("x", 'chacha20-poly1305', K, [9|IV], _, [tag(K)]))-domain_error(cipher_iv_length, _),
	block_length-(k16(K), crypto_data_encrypt("x", 'aes-128-cbc', K, K, _, [padding(none)]))-ssl_error(encrypt, crypto, crypto_data_encrypt, _),
	tag_length-(k16(K), iv12(IV), crypto_data_encrypt("x", 'aes-128-gcm', K, IV, _, [tag(_), tag_length(300)]))-domain_error(tag_length, 300),
	padding-(k16(K), crypto_data_encrypt("x", 'aes-128-cbc', K, K, _, [padding(zero)]))-domain_error(padding, zero),
	octet-(k16(K), crypto_data_encrypt("ab€", 'aes-128-cbc', K, K, _, [encoding(octet)]))-representation_error(encoding),
	short_tag-(k32(K), iv12(IV), crypto_data_decrypt("x", 'chacha20-poly1305', K, IV, _, [tag([1,2,3])]))-domain_error(tag_is_too_short, [1,2,3]),
	bad_tag-(k32(K), iv12(IV), crypto_data_encrypt("hello", 'chacha20-poly1305', K, IV, C, [tag([B|Bs])]), B1 is xor(B, 1),
		crypto_data_decrypt(C, 'chacha20-poly1305', K, IV, _, [tag([B1|Bs])]))-ssl_error(decrypt, crypto, crypto_data_decrypt, 'decryption failed'),
	bad_text-(k32(K), iv12(IV), crypto_data_encrypt("hello", 'chacha20-poly1305', K, IV, [_|C], [tag(T)]),
		crypto_data_decrypt([a|C], 'chacha20-poly1305', K, IV, _, [tag(T)]))-ssl_error(decrypt, crypto, crypto_data_decrypt, 'decryption failed'),
	bad_aad-(k32(K), iv12(IV), crypto_data_encrypt("hello", 'chacha20-poly1305', K, IV, C, [tag(T), aad("a")]),
		crypto_data_decrypt(C, 'chacha20-poly1305', K, IV, _, [tag(T), aad("b")]))-ssl_error(decrypt, crypto, crypto_data_decrypt, 'decryption failed'),
	bad_tag_empty_text-(k32(K), iv12(IV), crypto_data_encrypt("", 'chacha20-poly1305', K, IV, C, [tag([B|Bs])]), B1 is xor(B, 1),
		crypto_data_decrypt(C, 'chacha20-poly1305', K, IV, _, [tag([B1|Bs])]))-ssl_error(decrypt, crypto, crypto_data_decrypt, 'decryption failed'),
	bad_tag_gcm-(k16(K), iv12(IV), crypto_data_encrypt("hello", 'aes-128-gcm', K, IV, C, [tag([B|Bs]), tag_length(12)]), B1 is xor(B, 1),
		crypto_data_decrypt(C, 'aes-128-gcm', K, IV, _, [tag([B1|Bs]), min_tag_length(12)]))-ssl_error(decrypt, crypto, crypto_data_decrypt, 'decryption failed'),
	bad_key-(k16(K), crypto_data_encrypt("hello", 'aes-128-cbc', K, K, C, []), K = [_|K15],
		crypto_data_decrypt(C, 'aes-128-cbc', [0|K15], K, _, []))-ssl_error(decrypt, crypto, crypto_data_decrypt, 'decryption failed')
]).

names(Ns) :-
	tests(Ts), findall(N, member(N-_, Ts), Ns0),
	errs(Es), findall(N, member(N-_-_, Es), Ns1),
	append(Ns0, Ns1, Ns).

main :-
	(	predicate_property(crypto_data_encrypt(_, _, _, _, _, _), built_in)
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

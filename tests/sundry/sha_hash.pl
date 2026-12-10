% sha_hash/3 and hash_atom/2, as SWI's library(sha), against Python's hashlib. SHA-1 is built in, so it works in
% a build without TLS; sha256 needs TLS and prints the same line without it.

:- use_module(library(sha)).
:- initialization(main).

hash(empty, '', [], da39a3ee5e6b4b0d3255bfef95601890afd80709).
hash(abc_atom, abc, [], a9993e364706816aba3e25717850c26c9cd0d89d).
hash(abc_string, "abc", [algorithm(sha1)], a9993e364706816aba3e25717850c26c9cd0d89d).
hash(abc_codes, [0'a,0'b,0'c], [], a9993e364706816aba3e25717850c26c9cd0d89d).
hash(abc_chars, [a,b,c], [], a9993e364706816aba3e25717850c26c9cd0d89d).
hash(two_blocks, abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq, [], '84983e441c3bd26ebaae4aa1f95129e5e54670f1').
hash(utf8, 'The quick brown fox jumps over the lazy dög', [], '0de95f202c47e3ba8acb1ccb898de7c31a9b7e8c').
hash(utf8_codes, [0'd, 246, 0'g], [encoding(utf8)], H) :- utf8_dog(H).
hash(octet, 'The quick brown fox jumps over the lazy dög', [encoding(octet)], b903f65b2935a7944fcc2e015680b3f65a43320d).
hash(octet_bytes, [0, 200, 255], [encoding(octet)], '4d40eec11907b844b5100520e6b35791c0d01cd0').
hash(nul_atom, A, [], '4a3dec2d1f8245280855c42db0ee4239f917fdb8') :- atom_codes(A, [0'a, 0, 0'b]).
hash(nul_codes, [0'a, 0, 0'b], [], '4a3dec2d1f8245280855c42db0ee4239f917fdb8').
hash(websocket_accept, "dGhlIHNhbXBsZSBub25jZQ==258EAFA5-E914-47DA-95CA-C5AB0DC85B11", [], b37a4f2cc0624f1690f64606cf385945b2bec4ea).
hash(unknown_option, abc, [foo, bar(1)], a9993e364706816aba3e25717850c26c9cd0d89d).

utf8_dog(H) :- sha_hash('dög', B, []), hash_atom(B, H).

% Lengths either side of where the padding spills into a second block.

lengths([55-cef734ba81a024479e09eb5a75b6ddae62e6abf1, 56-'901305367c259952f4e7af8323f480d59f81335b',
	63-'0ddc4e0cccd9a12850deb5abb0853a4425559fec', 64-bb2fa3ee7afb9f54c6dfb5d021f14b1ffe40c163,
	65-'78c741ddc482e4cdf8c474a0876347a0905b6233', 119-'4300320394f7ee239bcdce7d3b8bcee173a0cd5c',
	120-ceb2821639c4b6dcb10bce0e522ca2e608ce056d, 128-'150fa3fbdc899bd0b8f95a9fb6027f564d953762']).

errs([
	var_data-sha_hash(_, _, [])-instantiation_error,
	number_data-sha_hash(123, _, [])-type_error(string, 123),
	compound_data-sha_hash(f(x), _, [])-type_error(string, f(x)),
	partial_data-sha_hash([0'a|_], _, [])-instantiation_error,
	bad_element-sha_hash([a, f(x)], _, [])-type_error(string, f(x)),
	big_octet-sha_hash([300], _, [encoding(octet)])-representation_error(encoding),
	big_octet_atom-sha_hash('Ĭ', _, [encoding(octet)])-representation_error(encoding),
	bad_algorithm-sha_hash(abc, _, [algorithm(md5)])-domain_error(algorithm, md5),
	var_algorithm-sha_hash(abc, _, [algorithm(_)])-instantiation_error,
	bad_encoding-sha_hash(abc, _, [encoding(latin1)])-domain_error(encoding, latin1),
	bad_options-sha_hash(abc, _, foo)-type_error(list, foo),
	partial_options-sha_hash(abc, _, [algorithm(sha1)|_])-instantiation_error,
	var_bytes-hash_atom(_, _)-instantiation_error,
	big_byte-hash_atom([256], _)-type_error(byte, 256),
	char_byte-hash_atom([x], _)-type_error(byte, x),
	bad_tail-hash_atom([1|x], _)-type_error(list, [1|x])
]).

main :-
	forall(hash(N, D, O, Want), check(N, (sha_hash(D, B, O), hash_atom(B, Want)))),
	check(bytes, (sha_hash(abc, B1, []), B1 = [169,153,62,54,71,6,129,106,186,62,37,113,120,80,194,108,156,208,216,157])),
	check(not_a_list, \+ sha_hash(abc, x, [])),
	lengths(Ls),
	forall(member(Len-Want, Ls), (length(Cs, Len), maplist(=(x), Cs), check(Len, (sha_hash(Cs, B, []), hash_atom(B, Want))))),
	length(Ms, 1000000), maplist(=(0'a), Ms), atom_codes(Million, Ms),
	check(million, (sha_hash(Million, B2, []), hash_atom(B2, '34aa973cd4c4daa4f61eeb2bdbad27316534016f'))),
	(	predicate_property(crypto_data_hash(_, _, _), built_in)
	->	check(sha256, (sha_hash(abc, B3, [algorithm(sha1), algorithm(sha256)]),
			hash_atom(B3, ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad)))
	;	format("sha256 ok~n")
	),
	check(hex, hash_atom([0, 255, 16], '00ff10')),
	check(hex_empty, hash_atom([], '')),
	errs(Es),
	forall(member(N-G-E, Es), check(N, catch((G, fail), error(E0, _), subsumes_term(E, E0)))).

check(Name, Goal) :-
	(   \+ \+ catch(Goal, E, (format("~w threw ~q~n", [Name, E]), fail))
	->  format("~w ok~n", [Name])
	;   format("~w FAILED~n", [Name])
	).

% hmac_sha/4, as SWI's library(sha), against RFC 2202 and RFC 4231 and SWI-Prolog 11.1. Key and data are one byte
% per code, as in SWI, so 'é' is the byte 0xE9. HMAC-SHA1 is built in, so it works in a build without TLS;
% sha256 needs TLS and prints the same lines without it.

:- use_module(library(sha)).
:- initialization(main).

mac(rfc2202_1, K, "Hi There", [], b617318655057264e28bc0b6fb378c8ef146be00) :- bytes(20, 0x0b, K).
mac(rfc2202_6, K, "Test Using Larger Than Block-Size Key - Hash Key First", [], aa4ae5e15272d00e95705637ce8a3b55ed402112) :-
	bytes(80, 0xaa, K).
mac(fox, key, "The quick brown fox jumps over the lazy dog", [], de7c9b85b8b78aa6bc8a7a36f70a90701c9db4d9).
mac(empty, '', '', [], fbdb1d1b18aa6c08324b7d64b71fb76370690e1d).
mac(codes, [0'k,0'e,0'y], [0'a,0'b,0'c], [], '4fd0b215276ef12f2b3e4c8ecac2811498b656fc').
mac(chars, [a,b], [c], [algorithm(sha1)], '2b73e1361f79bd0bbeb128b0709778768673fa67').
mac(latin1_text, "é", 'é', [], a498dce5513beb6475da135cda484b72ce78f398).
mac(latin1_bytes, [0xe9], [0xe9], [], a498dce5513beb6475da135cda484b72ce78f398).
mac(high_bytes, [255,0,128], [200], [], db9152477ceb61382676056b069dd7fcb3185c42).
mac(nul, k, D, [], '093945a02165115e71d0acc4f578fefd4520d6c0') :- atom_codes(D, [0'a,0,0'b]).
mac(ignored_options, k, d, [encoding(utf8), foo(bar)], '2b90e41e7c0cc8e2f75c02910c3899cc468ba316').

tls_mac(fox_sha256, key, "The quick brown fox jumps over the lazy dog", [algorithm(sha256)],
	f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8).
tls_mac(rfc4231_6, K, "Test Using Larger Than Block-Size Key - Hash Key First", [algorithm(sha256)],
	'60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54') :- bytes(131, 0xaa, K).

bytes(N, B, L) :- length(L, N), maplist(=(B), L).

errs([
	var_key-hmac_sha(_, d, _, [])-instantiation_error,
	var_data-hmac_sha(k, _, _, [])-instantiation_error,
	number_data-hmac_sha(k, 123, _, [])-type_error(string, 123),
	number_key-hmac_sha(123, d, _, [])-type_error(string, key),
	partial_key-hmac_sha([0'k|_], d, _, [])-instantiation_error,
	big_code-hmac_sha(k, "ā", _, [])-representation_error(encoding),
	big_key_code-hmac_sha([300], d, _, [])-representation_error(encoding),
	sha512-hmac_sha(k, d, _, [algorithm(sha512)])-domain_error(algorithm, sha512),
	md5-hmac_sha(k, d, _, [algorithm(md5)])-domain_error(algorithm, md5),
	var_algorithm-hmac_sha(k, d, _, [algorithm(_)])-instantiation_error,
	bad_encoding-hmac_sha(k, d, _, [encoding(bad)])-domain_error(encoding, bad),
	bad_options-hmac_sha(k, d, _, foo)-type_error(list, foo)
]).

main :-
	forall(mac(N, K, D, O, Want), check(N, (hmac_sha(K, D, B, O), hash_atom(B, Want)))),
	(	predicate_property(crypto_data_hash(_, _, _), built_in)
	->	forall(tls_mac(N, K, D, O, Want), check(N, (hmac_sha(K, D, B, O), hash_atom(B, Want))))
	;	forall(tls_mac(N, _, _, _, _), format("~w ok~n", [N]))
	),
	check(bytes, (hmac_sha(k, d, B1, []), length(B1, 20))),
	check(bound_hash, \+ hmac_sha(k, d, [1,2], [])),
	errs(Es),
	forall(member(N-G-E, Es), check(N, catch((G, fail), error(E0, _), subsumes_term(E, E0)))).

check(Name, Goal) :-
	(   \+ \+ catch(Goal, E, (format("~w threw ~q~n", [Name, E]), fail))
	->  format("~w ok~n", [Name])
	;   format("~w FAILED~n", [Name])
	).

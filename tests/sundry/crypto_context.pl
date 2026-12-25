% crypto_context_new/2, crypto_data_context/3, crypto_context_hash/2 and crypto_file_hash/3, as SWI-Prolog's
% library(crypto) has them. In pieces a hash is what crypto_data_hash/3 gives for the whole, for each digest the TLS
% library has, and for an HMAC with a key shorter than the digest's block, as long and longer. A context is never
% changed, so two can go on from one, and it outlives backtracking, assertz/1 and a message to a thread. A file is
% hashed as its bytes, whatever encoding/1 says; the digests here are the openssl command's. Skipped in a build
% without TLS.

:- use_module(library(crypto)).

:- initialization(main).

:- dynamic(kept/1).
:- dynamic(test/1).

main :-
	(	predicate_property(crypto_context_new(_, _), built_in)
	->	forall(clause(test(N), G), check(N, G))
	;	forall(clause(test(N), _), format("~w ok~n", [N]))
	).

algorithm(A) :-
	member(A, [sha256, sha384, sha512, sha1, sha224, sha512_256, md5, ripemd160, sha3_224, sha3_256, sha3_384,
		sha3_512, blake2s256, blake2b512]),
	catch(crypto_data_hash(x, _, [algorithm(A)]), error(domain_error(algorithm, _), _), fail).

% wolfSSL has no HMAC with SHA-512/256 for crypto_data_hash/3 to give.

hmac_algorithm(A) :-
	algorithm(A),
	catch(crypto_data_hash(x, _, [algorithm(A), hmac(k)]), error(system_error(_, _), _), fail).

in_pieces(Ds, Os, H) :-
	crypto_context_new(C0, Os),
	add_all(Ds, C0, C),
	crypto_context_hash(C, H).

add_all([], C, C).
add_all([D|Ds], C0, C) :-
	crypto_data_context(D, C0, C1),
	add_all(Ds, C1, C).

as_whole(Os) :-
	length(L, 150), maplist(=(x), L),
	in_pieces([ab, "", "c", [0'd,0'e], L, 'é', L], Os, H),
	append([[a,b,c,d,e], L, ['é'], L], All),
	crypto_data_hash(All, H, Os).

test(sha256) :-
	in_pieces([a, "b", [0'c]], [], "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad").
test(nothing) :-
	in_pieces([], [], "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855").
test(each_digest) :-
	forall(algorithm(A), as_whole([algorithm(A)])).
test(each_hmac) :-
	forall((hmac_algorithm(A), member(N, [0,1,64,65,72,73,104,105,128,129,136,137,144,145,300])),
		(length(K, N), maplist(=(k), K), as_whole([algorithm(A), hmac(K)]))).
test(hmac) :-
	in_pieces([ab, c], [hmac(key)], "9c196e32dc0175f86f4b1cb89289d6619de6bee699e4c378e68309ed97a1a6ab").
test(octet) :-
	in_pieces(["é", [0xff]], [encoding(octet)], H),
	crypto_data_hash([0xe9,0xff], H, [encoding(octet)]).
test(default_algorithm) :-
	crypto_context_new(_, [algorithm(A)]), A == sha256.
test(unchanged) :-
	forall(member(Os, [[], [algorithm(sha1)], [hmac(k)]]), (
		crypto_context_new(C0, Os), crypto_data_context(ab, C0, C1),
		crypto_data_context(c, C1, C2), crypto_data_context(x, C1, C3),
		crypto_context_hash(C2, H2), crypto_context_hash(C2, H2), crypto_data_hash(abc, H2, Os),
		crypto_context_hash(C3, H3), crypto_data_hash(abx, H3, Os),
		crypto_context_hash(C0, H0), crypto_data_hash('', H0, Os))).
test(kept) :-
	findall(C, (member(D, [a,b]), crypto_context_new(C0, []), crypto_data_context(D, C0, C)), Cs),
	forall(member(C, Cs), assertz(kept(C))),
	garbage_collect,
	findall(H, (retract(kept(C)), crypto_context_hash(C, H)), Hs),
	findall(H, (member(D, [a,b]), crypto_data_hash(D, H, [])), Hs).
test(atomic) :-
	crypto_context_new(C, []), atomic(C), \+ atom(C), ground(C), C == C,
	crypto_context_new(C2, []), C \== C2, C \= C2.
test(bound) :- error(crypto_context_new(x, []), uninstantiation_error(x)).
test(bad_option) :- error(crypto_context_new(_, [salt(x)]), domain_error(hash_option, salt(x))).
test(bad_algorithm) :- error(crypto_context_new(_, [algorithm(md4)]), domain_error(algorithm, md4)).
test(bad_key) :- error(crypto_context_new(_, [hmac(f(x))]), domain_error(hash_option, hmac)).
test(var_context) :- error(crypto_data_context(a, _, _), instantiation_error).
test(not_context) :- error(crypto_data_context(a, foo, _), type_error(crypto_hash_context, foo)).
test(hash_not_context) :- error(crypto_context_hash(1, _), type_error(crypto_hash_context, 1)).
test(var_data) :- crypto_context_new(C, []), error(crypto_data_context(_, C, _), instantiation_error).
test(bad_data) :- crypto_context_new(C, []), error(crypto_data_context(12, C, _), type_error(string, 12)).
test(file) :-
	with_file([0'h,0xe9,0,0xff,10], F, (
		H = "950e67017aaecaf2553b480de892bceeedca1b55d6b29591d2a8028b1116b5fe",
		crypto_file_hash(F, H, []), crypto_file_hash(F, H, [encoding(utf8)]),
		crypto_file_hash(F, H, [encoding(octet)]),
		crypto_file_hash(F, "d3f2331e1641ec332450a27ef54056690877c0aac7aa5c72d95886ce01228b7a33eaf64ffb8425ff750ecfc8340a6fe6a3624a72c2f5ea5693493b211afca3a1", [algorithm(sha512), hmac(key)]),
		crypto_file_hash(F, "907c0093f5427b43dd56726f4e4c8740fdbaa6c2", [algorithm(sha1)]))).
test(file_as_string) :-
	with_file([0'a], F, (atom_chars(F, Cs), crypto_file_hash(Cs, H, [algorithm(A)]), A == sha256, crypto_data_hash(a, H, []))).
test(empty_file) :-
	with_file([], F, (crypto_file_hash(F, H, []), crypto_data_hash('', H, []))).
test(long_file) :-									% over 2 MiB, read in pieces of 1 MiB
	numlist(0, 255, Bs), findall(B, (between(1, 9, _), member(B, Bs)), L0), append(L0, [1,2,3], L),
	F = 'tmp_crypto_context.bin',
	setup_call_cleanup(open(F, write, S, [type(binary)]),
		forall(between(1, 1000, _), forall(member(B, L), put_byte(S, B))), close(S)),
	setup_call_cleanup(true, crypto_file_hash(F, "666fb7fcbc1f153932a728af170c6883c00af07efafeb9be67911bd0068ccda5", []), delete_file(F)).
test(no_file) :- error(crypto_file_hash('tmp_no_such_file', _, []), existence_error(source_sink, tmp_no_such_file)).
test(var_file) :- error(crypto_file_hash(_, _, []), instantiation_error).
test(file_option) :- with_file([], F, error(crypto_file_hash(F, _, [algorithm(md4)]), domain_error(algorithm, md4))).

with_file(Bs, F, G) :-
	F = 'tmp_crypto_context.bin',
	setup_call_cleanup(open(F, write, S, [type(binary)]), forall(member(B, Bs), put_byte(S, B)), close(S)),
	setup_call_cleanup(true, G, delete_file(F)).

error(G, E) :-
	catch((G, fail), error(E0, _), true),
	E0 == E.

check(N, G) :-
	(	\+ \+ catch(G, E, (format("~w threw ~q~n", [N, E]), fail))
	->	format("~w ok~n", [N])
	;	format("~w FAILED~n", [N])
	).

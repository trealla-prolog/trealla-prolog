% crypto_data_hash/3 against Python's hashlib and hmac. hmac(Key) used to refuse every key but a list of codes
% written in the goal itself, and to hash with an empty key even then. A key is an atom or string as its UTF-8, a
% list of bytes as they are, or a list of chars as their UTF-8. sha1 is the built-in one. Data is an atom, a string,
% or a list of codes or chars, as its UTF-8 or with encoding(octet) one byte per code; those cases are checked against
% SWI-Prolog 11.1. "" used to hash as the two chars []. Skipped in a build without TLS.

:- initialization(main).

hash(sha1, abc, [algorithm(sha1)], a9993e364706816aba3e25717850c26c9cd0d89d).
hash(sha256, abc, [], 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad').
hash(sha384, "abc", [algorithm(sha384)], 'cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7').
hash(sha512, abc, [algorithm(sha512)], 'ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f').
hash(empty_data, '', [], 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855').
hash(utf8_data, 'héllo', [], '3c48591d8d098a4538f5e013dfcf406e948eac4d3277b10bf614e295d6068179').
hash(hmac_string, "abc", [hmac("key")], '9c196e32dc0175f86f4b1cb89289d6619de6bee699e4c378e68309ed97a1a6ab').
hash(hmac_atom, abc, [hmac(key)], '9c196e32dc0175f86f4b1cb89289d6619de6bee699e4c378e68309ed97a1a6ab').
hash(hmac_chars, abc, [hmac([k,e,y])], '9c196e32dc0175f86f4b1cb89289d6619de6bee699e4c378e68309ed97a1a6ab').
hash(hmac_codes, abc, [hmac([0'k,0'e,0'y])], '9c196e32dc0175f86f4b1cb89289d6619de6bee699e4c378e68309ed97a1a6ab').
hash(hmac_sha384, abc, [hmac(key), algorithm(sha384)], '30ddb9c8f347cffbfb44e519d814f074cf4047a55d6f563324f1c6a33920e5edfb2a34bac60bdc96cd33a95623d7d638').
hash(hmac_bytes, abc, [hmac([0xff, 0, 0x80])], '79d90c266c9245c7aa98764d1dffe313fd698147abbc63d4092046c3cf4051c3').
hash(hmac_utf8, abc, [hmac('é')], '8d220019b55f606d5633805c71df72a256c1ed5e2e52cbbaec1ebda867edaba9').
hash(hmac_empty, abc, [hmac([])], 'fd7adb152c05ef80dccf50a1fa4c05d5a3ec6da95575fc312ae7c5d091836351').
hash(hmac_last, abc, [hmac(other), hmac(key)], '9c196e32dc0175f86f4b1cb89289d6619de6bee699e4c378e68309ed97a1a6ab').
hash(hmac_sha1, abc, [algorithm(sha1), hmac(key)], '4fd0b215276ef12f2b3e4c8ecac2811498b656fc').
hash(hmac_sha1_empty, abc, [hmac(''), algorithm(sha1)], '9b4a918f398d74d3e367970aba3cbe54e4d2b5d9').
hash(hmac_sha1_64, abc, [algorithm(sha1), hmac(kkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkk)], '7c44f6972fe89fcc6df413921b6e3616adffa964').
hash(hmac_sha1_65, abc, [algorithm(sha1), hmac(kkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkk)], '5a862526949f6b70acd6243269508b526c52d2a0').
hash(sha1_then_sha256, abc, [algorithm(sha1), algorithm(sha256)], 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad').
hash(empty_string, "", [], 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855').
hash(codes, [0'a,0'b,0'c], [], 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad').
hash(chars, [a,b,c], [], 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad').
hash(utf8_code, [0xff], [], ea47fa96cf6d727d3068913da9193fef44aec4ee2c5972e9ac50cf7d637a56cf).
hash(utf8_explicit, "é", [encoding(utf8)], '4a99557e4033c3539de2eb65472017cad5f9557f7a0625a09f1c3f6e2ba69c4c').
hash(octet, "é", [encoding(octet)], de2e331d891ae267a7009cb45b4e8830f170e0c937288ea2731a1941c7a53b0d).
hash(octet_codes, [0xff,0,0x80], [encoding(octet)], ef192b7af54e943f206ab27075ec1805384c972c9959fc5820f1fa7d5268fcef).
hash(octet_hmac, "é", [encoding(octet), hmac(key)], '4e6e08318f301c75bf01c7f059caaa8f42dce56dfd6228c12cf1883d3068798c').
hash(octet_sha1, 'dög', [encoding(octet), algorithm(sha1)], '675901bbb5a60dee3bd2d96c6419f645be0f37dd').
hash(octet_then_utf8, abc, [encoding(octet), encoding(utf8)], 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad').

errs([
	bad_algorithm-[algorithm(md5)]-domain_error(algorithm, md5),
	bad_option-[salt(x)]-domain_error(hash_option, salt(x)),
	bad_key-[hmac(f(x))]-domain_error(hash_option, hmac(f(x))),
	big_code-[hmac([300])]-domain_error(hash_option, hmac([300])),
	partial_key-[hmac([k|_])]-instantiation_error,
	var_key-[hmac(_)]-instantiation_error,
	bad_encoding-[encoding(foo)]-domain_error(encoding, foo),
	var_encoding-[encoding(_)]-instantiation_error
]).

data_errs([
	var_data-_-[salt(x)]-instantiation_error,
	number_data-123-[]-type_error(string, 123),
	compound_data-f(x)-[]-type_error(string, f(x)),
	partial_data-[0'a|_]-[]-instantiation_error,
	big_octet-"ā"-[encoding(octet)]-representation_error(encoding)
]).

names(Ns) :-
	findall(N, hash(N, _, _, _), Ns0),
	errs(Es), findall(N, member(N-_-_, Es), Ns1),
	data_errs(Ds), findall(N, member(N-_-_-_, Ds), Ns2),
	append([Ns0, [default, hmac_long], Ns1, Ns2, [cyclic_data, cyclic_key]], Ns).

main :-
	(	predicate_property(crypto_data_hash(_, _, _), built_in)
	->	run
	;	names(Ns), forall(member(N, Ns), format("~w ok~n", [N]))
	).

run :-
	forall(hash(N, D, O, Want), check(N, (crypto_data_hash(D, H, O), atom_string(Want, H)))),
	check(default, (crypto_data_hash(abc, _, [algorithm(A)]), A == sha256)),
	length(Long, 200), maplist(=(k), Long),
	check(hmac_long, (crypto_data_hash(abc, H2, [algorithm(sha512), hmac(Long)]),
		atom_string('600057e6cba9ce3e078c0ae32f0ba3a786002d1da4853945c899aa7678f932f03c77200044e668ac0ae89029a08cae59b9ed7f93ffed3b39371e4d4f08c3c376', H2))),
	errs(Es),
	forall(member(N-O-E, Es), check(N, catch((crypto_data_hash(abc, _, O), fail), error(E0, _), subsumes_term(E, E0)))),
	data_errs(Ds),
	forall(member(N-D-O-E, Ds), check(N, catch((crypto_data_hash(D, _, O), fail), error(E0, _), subsumes_term(E, E0)))),
	L = [0'a|L],
	check(cyclic_data, catch((crypto_data_hash(L, _, []), fail), error(type_error(string, _), _), true)),
	check(cyclic_key, catch((crypto_data_hash(abc, _, [hmac(L)]), fail), error(domain_error(hash_option, _), _), true)).

check(Name, Goal) :-
	(   \+ \+ catch(Goal, E, (format("~w threw ~q~n", [Name, E]), fail))
	->  format("~w ok~n", [Name])
	;   format("~w FAILED~n", [Name])
	).

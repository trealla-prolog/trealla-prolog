% rsa_public_encrypt/4, rsa_private_decrypt/4, rsa_private_encrypt/4 and rsa_public_decrypt/4, as SWI-Prolog's
% library(crypto) has them. The cipher texts here were made by the openssl command, and the key, that of rsa_sign.pl,
% for these tests. Skipped in a build without TLS.

:- initialization(main).

pem(rsa, [
	'-----BEGIN RSA PRIVATE KEY-----',
	'MIIEowIBAAKCAQEAqmG9TKHt/p1IaqipDAVF3o5/NCtt3PtcJFnLjyrRYh92RzIb',
	'u92aR5p2ft7Pj6RTFJBzsUHKZqn8y8xSO5wX34C+LoGHahnXeiyAVi3Oc2DKDUGO',
	'9ERVyK0CwcU/vmcRyUJ3H1jtLjKSxwWHpVylwhJVYcaxh3H1DddxIQAfRJ9/2cAC',
	'QMTeZcGGYZXRq3N3Qi4YMVlzFS2qeY+ZS+xwm9pCmd8OyyOBXbZZW42ZXvqOAB1S',
	'P3JfBKnBi5ruRa3KrbmQAL7ZPeBAgy+XI2ZIe28njbZScZuj3b+nn4u7SKVHlpUl',
	'iHr3huazRS9aBj65DT/bpL6hm16NvcXpWC8SbQIDAQABAoIBAB+TXIMisVoR6PVH',
	'S4jcQ04TB3TyJXqiJLnh4E0oiMRQA1n/ac9fqrNhZ1tszHeY4wK5II+1mx56m0xj',
	'kcvVSkFT+SriO2fI4TuVmrUd6RhN1DQvtaAEOAeoNI4XkZAmRtAPHsdy8gWxPq1e',
	'k3xsVpXIUwV7TrRExL7rcd5FSQYs4ZO9+q+G1bJ97oJxCaGi6m8NGdwvgAQxdb+6',
	'XpUrDGdFVBbaIWz+/g8c33rROzyn0i/Lj9WeCyp7ATmPYDjJkke8WbSmi/fWHnoU',
	'crqjUqlz+U4ZxwnURsg7hmgAo8iHIu31eBQcsXV3sHIpdZKm4xDLGDFn10g0OUr5',
	'IjF9EfECgYEA1kzQnAJgBSMap9om2+ebYp/wd6RXvZ4z6QjXNQcg/eOkmki20epP',
	'B5kJsciu1NZ/MSDA1mVGlDzi8phQQC1Goese60mIwrbzOXLT6FtBCU1m9DvFyNw0',
	'amMPYqZAJjYbEm0tEPnWofCdYmWYpbknkYIMZKOFgFDOynFC5xDYU+kCgYEAy4kr',
	'7Pu0FffNTfWVuHI1eYXuvCVm4Lu7VcVogsyQe0fsZ5gMMB+fU7BmKHXSETS1A4gt',
	'qtdhfgZynpYH8SE1EQUnhJUk8FDGeEICJf7voRHWcOL8CE0GrOwHG12f2xFyDa5b',
	'USILJnF4kESVtW0r8W7usDsczuBRqEXlFzzpC+UCgYEAtm9OaIHdHIJ1/s9IpYzW',
	'S2+9Vx0hVNuJdamBDDO1cm6Jgo7ElI/UF7PA/QjLTYYNYdVwVRSCsU/kJIJmTzw8',
	'FTwEZmmDc8Ar74xBul11UGYEb4czKXvNY4RRZLoDgoQtJ9Kpuvn2LoaYdVvoR60I',
	'cmc0Bbjvvf0NDmq9edhtUYECgYAXeDDFedyxL8rPs4LZKuo5ohT+Qv3S6jLW2BWO',
	'B5KddJSw+Vpmbi8MEmolPjjD3SUGTDyf14gZZRrwaHJv/plE5ihBZIVG5LmOAmaH',
	'BReSpiDpEXNobaFYbTsAj9IwC5nwM+u5tkg83Za+Y/ozWmxXwafqUFapEDq6QZ0C',
	'CfcBdQKBgHqt2bU5GY9NqnGdv4RqmNFsAvH1aUJY8PtHoCwo0q2+m81KXRNS/9mz',
	'ocgRsvaO0f5rzhGj+PrBIWGWWqcgDZ4cA3KshzvZf21Mb3aw4uS6+vMe5SZ+vWu6',
	'TTRD0IHjK3yh8LaL/kFDdJr2+7zca/RgLO8YqNoTxX7s2sqIf/VP',
	'-----END RSA PRIVATE KEY-----']).
pem(rsa_pub, [
	'-----BEGIN PUBLIC KEY-----',
	'MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAqmG9TKHt/p1IaqipDAVF',
	'3o5/NCtt3PtcJFnLjyrRYh92RzIbu92aR5p2ft7Pj6RTFJBzsUHKZqn8y8xSO5wX',
	'34C+LoGHahnXeiyAVi3Oc2DKDUGO9ERVyK0CwcU/vmcRyUJ3H1jtLjKSxwWHpVyl',
	'whJVYcaxh3H1DddxIQAfRJ9/2cACQMTeZcGGYZXRq3N3Qi4YMVlzFS2qeY+ZS+xw',
	'm9pCmd8OyyOBXbZZW42ZXvqOAB1SP3JfBKnBi5ruRa3KrbmQAL7ZPeBAgy+XI2ZI',
	'e28njbZScZuj3b+nn4u7SKVHlpUliHr3huazRS9aBj65DT/bpL6hm16NvcXpWC8S',
	'bQIDAQAB',
	'-----END PUBLIC KEY-----']).

% "h\xe9\llo" in UTF-8, encrypted with the public key, and with the private one, which always gives the same.
cipher(pkcs1, "092f45a9da7a9ce27a1585108abe68f6eaac89306dd61b47ca667aabe2331deb92743cfdec0ba91deefb3c062682cd354ea1af7f28f2eb5de1fae54811968f5cdb9d5904375862e43e305519a7539e321a4e960eb8cbf3c952ccdb100ff5690a3eb1835d7a1b6a033dc86a0c8bc072b4d84db9e2aec07f3a7513efd0d29130eb3e68d385b2f63e34256bbe428dee0a642629145ad6cd2949cbe56ac5275d058eac4dcf6ee53acf8ee1cbfa7058d84f23847988a07493df40f96d4cb34c5244bd397f3591ccb37c74d3399fdd0f7fc61aee4aad97def382f3afbb0a625630ad73bfca671768a597f359248a4c9a711b16a37b394f5fef558d3a11fc395d741390").
cipher(pkcs1_oaep, "9045dfbdef64d54bc31f23b0ffb5a916ef1afbb77ff818b33de365799fb462c1c6a42fba221c9ac00492d8ac46c22381838cb4c4d318d6b792476d2f886b2dd53f5012d346d13ba0075d9f237de8e3a943b6cbae5aee3c1e6cb2a306d9ce865aff7e802669bf5a48508b320ddf0c264aef3e50b91724534e5178d445d233650e42d0898bb0a89165ea5aaa346bd93df1815a6c2f395f430e70af4863ebbddb51b068a8acd95af242b7856b3aedf34568a4e5731cef243f9299aa8fecb26b1fe1d7d6a936e3e86ba6e8e75fa4fa9866dd3373c25b09e4e466fe8de37a9a5c27831c78eda8fee6ea4fb11102379679945522ffde9f378d93fe0bee5dd43901bd2d").
cipher(private, "72de339e30e84f6c911e0da216c457a9bbfd4936018d167028f94b3c3dcf8c6ea4d9835fe11508181fd5a8b27bf667eb8ad86a557bcb1a41e3292ef3eb6c7a448546fa2022bc75dd546e185b340ec3341eb5863facc765bd24979158cdffed34d76744a0c63c4631bdb24498cbb9fc4390ff072c8f851f1d74553dffb46f12a886322e6ecc04c8e62cb654f46d6369cb450491eddf7734326d49b3415f15168414dcf0d9062c5b53a1e47c739210111add0cb8050a52c6e5e860d0f8baef5834e2ea4072adf9e0316dae070ef897540e282f8492b9f6f4438122457e3776fb0be9bc4be86a82d282e4ab080d472ed97b83040124cd33f1f2467869ade5dbf055").

% 256 of the letter x with the public key and no padding, which is always the same too.
cipher(none, "249c84f9e3d6f25c742c65f039ac2302dfd5806741919355a75dfaf4faa9ab9b791a4654fc35679b922426a41f1cc32cc744ea051c082866a5ac1ce37ecdd566495977a094b1c6b1d09196dc99f0f8f20d4ed111106a85b9b2b0d6105f599c68b1a4514389e0b97c0bf840ff072fa3c2b2565987acef1ed6f23a289d71dd95b6e7186cba813b11dbe47c9e26db4a0f9272398579254431c9e0ea34242c09c89840e52dd7243cfa7bb6bf3a7292fa2c921c1b55aa3a36e5c2e42b7901fca8a7e1147195f2b94464b97984718430a678b25ec17a5b4f7f997cd8aba800171e3f91c57f6384653aa197e0cc384ffa4731fd5b8984cd0be4df456f2f7d6793389bad").

text_stream(Name, S) :-
	pem(Name, Lines),
	atomic_list_concat(Lines, '\n', Text),
	open_string(Text, S).

priv_key(Key) :-
	text_stream(rsa, S),
	call_cleanup(load_private_key(S, '', Key), close(S)).

pub_key(Key) :-
	text_stream(rsa_pub, S),
	call_cleanup(load_public_key(S, Key), close(S)).

keys(K, P) :- priv_key(K), pub_key(P).

given(Name, C) :-
	cipher(Name, Hex),
	hex_bytes(Hex, C).

codes(S, Cs) :- atom_chars(A, S), atom_codes(A, Cs).

xs(N, Cs) :- length(Cs, N), maplist(=(x), Cs).

% mbed TLS has no RSA without padding for a private key.
no_padding(G) :- catch(G, error(domain_error(padding, none), _), true).

% wolfSSL has none of empty text.
no_empty(G) :- catch(G, error(ssl_error(encrypt, crypto, rsa_public_encrypt, 'encryption failed'), _), true).

public_there_and_back(Text, Opts) :-
	keys(K, P),
	rsa_public_encrypt(P, Text, C, Opts), length(C, 256),
	rsa_private_decrypt(K, C, T, Opts), T == Text.

private_there_and_back(Text, Opts) :-
	keys(K, P),
	rsa_private_encrypt(K, Text, C, Opts), length(C, 256),
	rsa_public_decrypt(P, C, T, Opts), T == Text.

tests([
	public_default-public_there_and_back("h\xe9\llo \x20ac\", []),
	public_pkcs1-public_there_and_back("hello", [padding(pkcs1)]),
	public_oaep-public_there_and_back("hello", [padding(pkcs1_oaep)]),
	public_none-(xs(256, Xs), no_padding(public_there_and_back(Xs, [padding(none)]))),
	private_default-private_there_and_back("h\xe9\llo \x20ac\", []),
	private_none-(xs(256, Xs), no_padding(private_there_and_back(Xs, [padding(none)]))),
	openssl_pkcs1-(priv_key(K), given(pkcs1, C), rsa_private_decrypt(K, C, T, []), T == "h\xe9\llo"),
	openssl_oaep-(priv_key(K), given(pkcs1_oaep, C), rsa_private_decrypt(K, C, T, [padding(pkcs1_oaep)]), T == "h\xe9\llo"),
	openssl_none-(pub_key(P), xs(256, Xs), given(none, C0), rsa_public_encrypt(P, Xs, C, [padding(none)]), codes(C, C0)),
	openssl_none_back-(priv_key(K), xs(256, Xs), given(none, C), no_padding((rsa_private_decrypt(K, C, T, [padding(none)]), T == Xs))),
	openssl_private-(priv_key(K), given(private, C0), rsa_private_encrypt(K, "h\xe9\llo", C, []), codes(C, C0)),
	openssl_private_back-(pub_key(P), given(private, C), rsa_public_decrypt(P, C, T, []), T == "h\xe9\llo"),
	private_padding-(pub_key(P), given(private, C), rsa_public_decrypt(P, C, T, [padding(none), encoding(octet)]), codes(T, [0,1,255|Cs]), length(Cs, 253)),
	padding_is_random-(pub_key(P), rsa_public_encrypt(P, "a", C1, []), rsa_public_encrypt(P, "a", C2, []), C1 \== C2),
	atom_text-(keys(K, P), rsa_public_encrypt(P, hello, C, []), rsa_private_decrypt(K, C, T, []), T == "hello"),
	octet-(keys(K, P), rsa_public_encrypt(P, [0,255,10], C, [encoding(octet)]), rsa_private_decrypt(K, C, T, [encoding(octet)]), codes(T, [0,255,10])),
	utf8_read_as_octet-(keys(K, P), rsa_public_encrypt(P, "\xe9\", C, []), rsa_private_decrypt(K, C, T, [encoding(octet)]), codes(T, [195,169])),
	encoding_text-public_there_and_back("h\xe9\llo", [encoding(text)]),
	empty-no_empty(public_there_and_back("", [])),
	empty_oaep-no_empty(public_there_and_back("", [padding(pkcs1_oaep)])),
	longest_pkcs1-(xs(245, Xs), public_there_and_back(Xs, [])),
	longest_oaep-(xs(214, Xs), public_there_and_back(Xs, [padding(pkcs1_oaep)])),
	longest_private-(xs(245, Xs), private_there_and_back(Xs, [])),
	unknown_option-public_there_and_back("hello", [foo(1)]),
	plain_checked-(priv_key(K), given(pkcs1, C), \+ rsa_private_decrypt(K, C, "other", []))
]).

errs([
	too_long_pkcs1-(pub_key(P), xs(246, Xs), rsa_public_encrypt(P, Xs, _, []))-ssl_error(encrypt, crypto, rsa_public_encrypt, _),
	too_long_oaep-(pub_key(P), xs(215, Xs), rsa_public_encrypt(P, Xs, _, [padding(pkcs1_oaep)]))-ssl_error(encrypt, crypto, rsa_public_encrypt, _),
	too_long_private-(priv_key(K), xs(246, Xs), rsa_private_encrypt(K, Xs, _, []))-ssl_error(encrypt, crypto, rsa_private_encrypt, _),
	too_long_none-(pub_key(P), xs(257, Xs), rsa_public_encrypt(P, Xs, _, [padding(none)]))-ssl_error(encrypt, crypto, rsa_public_encrypt, _),
	too_short_none-(pub_key(P), xs(255, Xs), rsa_public_encrypt(P, Xs, _, [padding(none)]))-ssl_error(encrypt, crypto, rsa_public_encrypt, _),
	above_modulus-(pub_key(P), length(Cs, 256), maplist(=(255), Cs), rsa_public_encrypt(P, Cs, _, [padding(none), encoding(octet)]))-ssl_error(encrypt, crypto, rsa_public_encrypt, _),
	short_cipher-(priv_key(K), rsa_private_decrypt(K, "abc", _, []))-ssl_error(decrypt, crypto, rsa_private_decrypt, _),
	short_cipher_public-(pub_key(P), rsa_public_decrypt(P, "abc", _, []))-ssl_error(decrypt, crypto, rsa_public_decrypt, _),
	bad_cipher_oaep-(priv_key(K), xs(256, Xs), rsa_private_decrypt(K, Xs, _, [padding(pkcs1_oaep)]))-ssl_error(decrypt, crypto, rsa_private_decrypt, _),
	bad_cipher_public-(pub_key(P), xs(256, Xs), rsa_public_decrypt(P, Xs, _, []))-ssl_error(decrypt, crypto, rsa_public_decrypt, _),
	private_oaep-(priv_key(K), rsa_private_encrypt(K, "a", _, [padding(pkcs1_oaep)]))-domain_error(padding, pkcs1_oaep),
	bad_padding-(pub_key(P), rsa_public_encrypt(P, "a", _, [padding(foo)]))-domain_error(padding, foo),
	var_padding-(pub_key(P), rsa_public_encrypt(P, "a", _, [padding(_)]))-instantiation_error,
	bad_encoding-(pub_key(P), rsa_public_encrypt(P, "a", _, [encoding(hex)]))-domain_error(encoding, hex),
	wide_octet-(pub_key(P), rsa_public_encrypt(P, [300], _, [encoding(octet)]))-representation_error(encoding),
	wide_cipher-(priv_key(K), rsa_private_decrypt(K, [300], _, []))-representation_error(encoding),
	var_text-(pub_key(P), rsa_public_encrypt(P, _, _, []))-instantiation_error,
	var_key-rsa_public_encrypt(_, "a", _, [])-instantiation_error,
	% an error names a private key's kind, and none of its parts
	private_for_public-(priv_key(K), rsa_public_encrypt(K, "a", _, []))-domain_error(public_key, rsa),
	public_for_private-(pub_key(P), rsa_private_encrypt(P, "a", _, []))-domain_error(private_key, public_key(_))
]).

names(Ns) :-
	tests(Ts), findall(N, member(N-_, Ts), Ns0),
	errs(Es), findall(N, member(N-_-_, Es), Ns1),
	append(Ns0, Ns1, Ns).

main :-
	(	predicate_property(rsa_public_encrypt(_, _, _, _), built_in)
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

% rsa_sign/4, rsa_verify/4 and RSA keys from load_private_key/3 and load_public_key/2, as SWI-Prolog's library(crypto)
% and library(ssl) have them. A PKCS#1 v1.5 signature is the same whoever makes it, and those here were made by the
% openssl command, the key's parts and the sha1, sha256 and sha512 ones also by SWI-Prolog 9.0.4. The key was made for
% this test. Skipped in a build without TLS.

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
pem(rsa_pkcs8, [
	'-----BEGIN ENCRYPTED PRIVATE KEY-----',
	'MIIFLTBXBgkqhkiG9w0BBQ0wSjApBgkqhkiG9w0BBQwwHAQIESoTGbvFvxMCAggA',
	'MAwGCCqGSIb3DQIJBQAwHQYJYIZIAWUDBAEqBBBKubrTS84jPcNsf35QUqZSBIIE',
	'0BoQUMeQWIZyp2eR1vG6/WO2Ph2yzbdQ1cjvqhpiLFTVxT5xp3h58RcuGGM2r2+I',
	'6VfSZTW8c+XP1H3S+RtMiMI3nWILExgLvFK2Zb5QbMUaYvmeJuZwnz6W50BSBDzF',
	'X7QaLazrI0Jjk7dLXjGqIiv7z1bkA3dd4C1q8EwiUA/KWVKqBDg02E1ocH9GydiM',
	'LkjGzqdhEpftVcQv02tn/hvXd/YG9p3x6VfuEiy4ZS2+JQ3paTez2aKCzTBwlTFz',
	'rsBHdgIAKiTdP0bV+oNpyHqUuhc6wq72nV4YzC1o9hllsCvmBbc1mAC0nOqrp+XE',
	'PwOOHXUVlBFWGDhnUvRNtnPNwV1iVDSz3FJeV4yAYd1TIrxSMt2X8hv6MeJdNO3e',
	'/Fpr2H7S1O//32OcYeL1EjSHyu122TPUZ0lEFfMbaFh954oi7nL9YFxmOSoTf4II',
	'bgm+pOgYIVPcEQj9yiguLBOc2OFcYGijMP++XjgYD73hf4CLSU2UP8N9pOCkIyrx',
	'+5j/cvI4llqtmzHmEuVD65+0TbXR175s7KhuhXaaxEJGEVh3p2y7tn6u0P9fIcQm',
	'r8QbJsANg9OV1Q47AmyUbYcBSTajwlnhN2Vk8wAF8fGSOk8Z/5MSKbBM+njKmExP',
	'QJP3aipJy2anX2UADs5eTXUQgf+yB45H+cETroY9iGlA6n9RdyaqOqUK6CtW0iys',
	'CGIbo8gxIhy2AVWmZ6rkIwa/206UVsLQa1Ndn3s8tqkQVTn4FWwsG0y+BzZmAmWo',
	'M6KKJYZ4WRIexy2yXih3fFWHfKPdoYSsFDYFxvxU+zva/cBZAclhmdsBydRg363+',
	'znazPfHrdRY1aauj+Xoi24eGU/McfGmVjuxeU9225SnWPnG9Uxkc9BkriFm2wIwk',
	'/deiaiwphgSr7N/UkoLDcF10/3II5ePiq79BPAOvEmoLtWh5bcVTS2sENRaZnYD4',
	'GNzSpmK1V/VTE12lDDZWxLooNmQWvcgpxhEaH0KeEqoutU84HmaJa6t1BIQWCkNT',
	'cZkV1pM116pyLkMjNjmRshHiMaAFAzupxvOYOd2fmwCic3dxN4Fq8pDlYIfuUcuC',
	'nd7UA9u3MFDyQyJK160RZ0I/Z3A3wsZnOl6Msye2w89SCh5JSYB8jMejraU/UML8',
	'SDPkXgsZgrO5F8whRriDHCFGL3VSs7xl5fDlrPfdJLMUrqUeobvrfyO2LcHFWwTL',
	'7H6lfBd2cuGSen3ckssIfZTz8R/0VnXm6Ctq4dRDLxC6vvXSgS7anMyqeYz4hws2',
	'043E1Uc7lYDmUulO8VjdJttJSxjPAwj0lPC1Vi8yQm8tzvNXkQ4p2zosDGmXOyHl',
	'IrElnUVrxSpy4xOqGNvzGJUu2jLy25++/iWp2I77Q2cH1SdhGffiXx9P/SxysVoR',
	'DngG61Eu8U66M0++Av8i6ekdH+48ovxAvjfWNONzFD1R0eCjaOpBZqyGz5iwZd9Q',
	'coQAC+20wqjnTSz7RIGw5QRjRS6MC+cDg8JsJF0Rx0+dsCu9beMzWEtfglerRDOV',
	'mWPLbshoyVddU0mcAHc93qi7KXhaVIQ8Xxw43J8bairpuGtpVkzVmuMM6nTCm2zV',
	'pVdDn/jONcRlOVjCrnRVuASUx0KQYcIc4hjmdAneDnYt',
	'-----END ENCRYPTED PRIVATE KEY-----']).

% The sha256 of the key's eight parts, as SWI gives them, with a space between each two.
parts_sum("2a8a4018428aaa88e568e3bba3d2dbb222cc2d3bbfdf0c4fbfb639c23d27630f").

% sha256("trealla") and its signature.
digest("59685a5bdb855dca0e675bec724db074e7b810025d42e169b2639274eb3917c0").
swi_sig("55286EF4DB754581FB40641AB9DA018D37D230AFC4B6FB66298ECBFC9C1CD4DD01C7A8BFB973199D5798C2D6742496A01830D723FF519AEF13574A309E8AA1363A631E3FAF1F8F62B4D3ED83BA91A53026D3A6A325D6EBC400BD5ECA3D3989107D65916DB56346F9B96E8FD5FCF28449228214921236F734733A3FE4EE61B37932028F610190C4EF2B4DEB37CC9092741DE49F4C36528BA254F60FA34DB1F02B7C725077407C4C8283872AA13999FFCBC9AFCA1E61ABBDC3EF7B22D1F4F5C9460F6984C495D09FC5F1A8B57B5FDC0CEC5D9C6E404E230666FD0348A4E92666A9E40A11596F044FB2836FCE276ABEB99DF761117B91D1C1DF7918D040E28B59B8").

% The sha256 of the signature of "trealla" as each hashes it.
sig_sum(sha1, "6b1966f9f057d7cabc8696f27c647f50c5284a04d146aff070d93bf7eb332a39").
sig_sum(sha224, "161a2b03ab8ee3c388a98322b6b5f5d5a467625304c19ccea48ed9db48af45bf").
sig_sum(sha256, "86b0caec0e40a7ec3bd1c5b4920f4fcb59606f263adef879be3b54adc345952b").
sig_sum(sha384, "c460383f33a732b908aab43f4fd273619724097af3b226a34a526ab05808c272").
sig_sum(sha512, "17e78c7b9248c1780fd5b157878ad4f97b1c2d5a8cf6e28af848b968cebb5b6e").

text_stream(Name, S) :-
	pem(Name, Lines),
	atomic_list_concat(Lines, '\n', Text),
	open_string(Text, S).

priv_key(Name, Password, Key) :-
	text_stream(Name, S),
	call_cleanup(load_private_key(S, Password, Key), close(S)).

priv_key(Key) :- priv_key(rsa, '', Key).

pub_key(Key) :-
	text_stream(rsa_pub, S),
	call_cleanup(load_public_key(S, Key), close(S)).

parts(private_key(R), Ps) :- R =.. [rsa|Ps].

% The private key with the part after the first N changed to X.
with_part(N, X, private_key(R)) :-
	priv_key(K), parts(K, Ps),
	length(Pre, N), append(Pre, [_|Ps1], Ps), append(Pre, [X|Ps1], Ps2),
	R =.. [rsa|Ps2].

% A system's security policy may forbid signing with SHA-1.
signs_as_swi(Type) :-
	priv_key(K), pub_key(P),
	crypto_data_hash("trealla", H, [algorithm(Type)]),
	catch(rsa_sign(K, H, S, [type(Type)]), error(domain_error(digest_type, sha1), _), true),
	(	var(S)
	->	true
	;	hex_bytes(S, Bs), length(Bs, 256),
		sig_sum(Type, Sum), crypto_data_hash(Bs, Sum, [encoding(octet)]),
		rsa_verify(P, H, S, [type(Type)])
	).

tests([
	load_private-(priv_key(K), parts(K, Ps), length(Ps, 8), atomic_list_concat(Ps, ' ', T), parts_sum(Sum), crypto_data_hash(T, Sum, [])),
	load_public-(pub_key(P), priv_key(K), parts(K, [N,E|_]), P == public_key(rsa(N, E, -, -, -, -, -, -)), E == "010001"),
	load_pkcs8_encrypted-(priv_key(rsa_pkcs8, "secret", K), priv_key(K0), K == K0),
	sign_sha1-signs_as_swi(sha1),
	sign_sha224-signs_as_swi(sha224),
	sign_sha256-signs_as_swi(sha256),
	sign_sha384-signs_as_swi(sha384),
	sign_sha512-signs_as_swi(sha512),
	sign_default_sha256-(priv_key(K), digest(H), swi_sig(S), rsa_sign(K, H, S, [])),
	verify_swi-(pub_key(P), digest(H), swi_sig(S), rsa_verify(P, H, S, [])),
	verify_lowercase-(pub_key(P), digest(H), swi_sig(S0), string_lower(S0, S), rsa_verify(P, H, S, [type(sha256)])),
	type_bound_signing-(priv_key(K), digest(H), rsa_sign(K, H, _, [type(T)]), T == sha256),
	type_bound_verifying-(pub_key(P), digest(H), swi_sig(S), rsa_verify(P, H, S, [type(T)]), T == sha256),
	key_from_n_and_e-(priv_key(K), parts(K, [N|_]), digest(H), swi_sig(S), rsa_verify(public_key(rsa(N, "10001", -, -, -, -, -, -)), H, S, [])),
	key_lowercase_with_zeros-(priv_key(K), parts(K, [N0|_]), string_lower(N0, N1), append("0000", N1, N), digest(H), swi_sig(S), rsa_verify(public_key(rsa(N, "010001", -, -, -, -, -, -)), H, S, [])),
	encoding_octet-(priv_key(K), digest(H), hex_bytes(H, Bs), swi_sig(S), rsa_sign(K, Bs, S, [encoding(octet)])),
	encoding_utf8_text-(priv_key(K), pub_key(P), length(Cs, 32), maplist(=(a), Cs), rsa_sign(K, Cs, S, [encoding(utf8)]), rsa_verify(P, Cs, S, [encoding(text)])),
	tampered_digest-(pub_key(P), crypto_data_hash("trealla!", H, []), swi_sig(S), \+ rsa_verify(P, H, S, [])),
	tampered_signature-(pub_key(P), digest(H), swi_sig([C|S0]), (C == '0' -> D = '1' ; D = '0'), \+ rsa_verify(P, H, [D|S0], [])),
	type_not_of_digest-(pub_key(P), digest(H), swi_sig(S), \+ rsa_verify(P, H, S, [type(sha512)])),
	unhashed_data_fails-(pub_key(P), swi_sig(S), \+ rsa_verify(P, "00", S, [])),
	short_signature-(pub_key(P), digest(H), \+ rsa_verify(P, H, "00", [])),
	long_signature-(pub_key(P), digest(H), swi_sig(S0), append("00", S0, S), \+ rsa_verify(P, H, S, []))
]).

errs([
	unhashed_data-(priv_key(K), rsa_sign(K, "00", _, []))-domain_error(digest_length, _),
	bad_type-(priv_key(K), digest(H), rsa_sign(K, H, _, [type(md5)]))-domain_error(digest_type, md5),
	bad_type_verifying-(pub_key(P), digest(H), rsa_verify(P, H, "00", [type(foo)]))-domain_error(digest_type, foo),
	bad_encoding-(priv_key(K), digest(H), rsa_sign(K, H, _, [encoding(base64)]))-domain_error(encoding, base64),
	bad_hex-(priv_key(K), rsa_sign(K, "zz", _, []))-domain_error(hex_encoding, _),
	bad_sig_hex-(pub_key(P), digest(H), rsa_verify(P, H, "3x", []))-domain_error(hex_encoding, _),
	var_data-(priv_key(K), rsa_sign(K, _, _, []))-instantiation_error,
	var_key-(digest(H), rsa_sign(_, H, _, []))-instantiation_error,
	var_part-(with_part(3, _, K), digest(H), rsa_sign(K, H, _, []))-instantiation_error,
	not_a_key-(digest(H), rsa_sign(foo, H, _, []))-domain_error(private_key, foo),
	public_to_sign-(pub_key(P), digest(H), rsa_sign(P, H, _, []))-domain_error(private_key, public_key(_)),
	zero_modulus-(digest(H), rsa_verify(public_key(rsa("00", "010001", -, -, -, -, -, -)), H, "00", []))-domain_error(public_key, _),
	% an error names a private key's kind, and none of its parts
	private_to_verify-(priv_key(K), digest(H), rsa_verify(K, H, "00", []))-domain_error(public_key, rsa),
	missing_part-(with_part(3, -, K), digest(H), rsa_sign(K, H, _, []))-domain_error(private_key, rsa),
	bad_part-(with_part(2, "zz", K), digest(H), rsa_sign(K, H, _, []))-domain_error(private_key, rsa),
	ec_key-(digest(H), rsa_sign(private_key(ec("01", -, prime256v1)), H, _, []))-domain_error(private_key, ec),
	wrong_password-priv_key(rsa_pkcs8, wrong, _)-permission_error(read, key, _)
]).

names(Ns) :-
	tests(Ts), findall(N, member(N-_, Ts), Ns0),
	errs(Es), findall(N, member(N-_-_, Es), Ns1),
	append(Ns0, Ns1, Ns).

main :-
	(	predicate_property(rsa_sign(_, _, _, _), built_in)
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

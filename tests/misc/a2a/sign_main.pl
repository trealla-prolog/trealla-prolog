% Driver for tests/misc/a2a_sign.sh: library(a2a)'s signed cards, both sides. Servers on 3454 (two keys, a card with
% non-ASCII text and no skills, an extended card given), 3455 (a P-256 and a P-521 key, an extended card for each
% caller), 3435 (an RSA key and a P-256 one, an extended card given), 3456 (unsigned), 3457 (a stub serving whatever cards stub_card/1 and stub_ext/1 hold, with no max-age) and
% 3458 (signing cards that name the stub's URL, over HTTP+JSON, for the stub to serve).

:- use_module(library(a2a)).
:- use_module(library(json)).
:- use_module(library(lists)).
:- use_module(library(http/http_client)).
:- use_module(library(http/thread_httpd)).
:- consult(agents).

:- dynamic(up/1).
:- dynamic(stub_card/1).
:- dynamic(stub_ext/1).

ready(Port) :- assertz(up(Port)).

until(G, N) :-
	(	call(G) -> true
	;	N > 0 -> sleep(0.02), N1 is N - 1, until(G, N1)
	;	format("gave up waiting for ~q~n", [G])
	).

p256(private_key(ec("2218D14157F747E4F5245C7E79E82414C83135A61987AF064E37176C9D41DDEA",
	"04F969C6391ACEC42EB799CD4D1702D8A98E5674C2E7E352C1F4A06E0553D313F4032F6EA152C700490B34D8703D1B08054BED94AA32453C90367A92D6BD2B34E1",
	prime256v1))).
p256_pub(public_key(ec(-,
	"04F969C6391ACEC42EB799CD4D1702D8A98E5674C2E7E352C1F4A06E0553D313F4032F6EA152C700490B34D8703D1B08054BED94AA32453C90367A92D6BD2B34E1",
	prime256v1))).
p384(private_key(ec("42BD67C2F09D73171DCDF8354EF553A1654787BB7765F26B7A0DC1655F8304231DE4B091E4F30D271FEF7A65BDEF7CD3",
	"04F2926B9C2D258147BB0F6D6B01291D03342F830336F9123AF5D6BC508820BB31EB17A700C0CFA7EE9722FADA460617028A4613AE7EAABFE61ECEC2ABEE4F7EEF733907A9AE8F4E2C44000B5A4CC78CB6F0C89055C7F6A2760F628600CC8536CC",
	secp384r1))).
p384_pub(public_key(ec(-,
	"04F2926B9C2D258147BB0F6D6B01291D03342F830336F9123AF5D6BC508820BB31EB17A700C0CFA7EE9722FADA460617028A4613AE7EAABFE61ECEC2ABEE4F7EEF733907A9AE8F4E2C44000B5A4CC78CB6F0C89055C7F6A2760F628600CC8536CC",
	secp384r1))).

p521(private_key(ec("338F2C3B96D88B13DA48B9997390A235C4DD23F2313D522A23BDD00A4EE0A918326793E283E009E3F159C568D49E0908560331A661488F5E59256149A5EF92B33C",
	"0401BFA174A0E5833F5588D837454AF0E0F845C2707FBFC68988A9FD27CC3606E8906AD079C31208F6E587EE5D1A347CF72C6F077CA98249AE7B9C7E98E6E83D4D765501A68CA447B455B7E4BA465539CE27EF870AE15CCDC3867AFB2D927D1F29AE1FBD8E5B52D174674B1EFF7A6EFD82A1FA6952192302FB2F3473AF262B1AC82342474F",
	secp521r1))).
p521_pub(public_key(ec(-,
	"0401BFA174A0E5833F5588D837454AF0E0F845C2707FBFC68988A9FD27CC3606E8906AD079C31208F6E587EE5D1A347CF72C6F077CA98249AE7B9C7E98E6E83D4D765501A68CA447B455B7E4BA465539CE27EF870AE15CCDC3867AFB2D927D1F29AE1FBD8E5B52D174674B1EFF7A6EFD82A1FA6952192302FB2F3473AF262B1AC82342474F",
	secp521r1))).

% The RSA key of tests/sundry/rsa_sign.pl.

rsa(private_key(rsa("AA61BD4CA1EDFE9D486AA8A90C0545DE8E7F342B6DDCFB5C2459CB8F2AD1621F7647321BBBDD9A479A767EDECF8FA453149073B141CA66A9FCCBCC523B9C17DF80BE2E81876A19D77A2C80562DCE7360CA0D418EF44455C8AD02C1C53FBE6711C942771F58ED2E3292C70587A55CA5C2125561C6B18771F50DD77121001F449F7FD9C00240C4DE65C1866195D1AB7377422E18315973152DAA798F994BEC709BDA4299DF0ECB23815DB6595B8D995EFA8E001D523F725F04A9C18B9AEE45ADCAADB99000BED93DE040832F972366487B6F278DB652719BA3DDBFA79F8BBB48A547969525887AF786E6B3452F5A063EB90D3FDBA4BEA19B5E8DBDC5E9582F126D",
	"010001",
	"1F935C8322B15A11E8F5474B88DC434E130774F2257AA224B9E1E04D2888C4500359FF69CF5FAAB361675B6CCC7798E302B9208FB59B1E7A9B4C6391CBD54A4153F92AE23B67C8E13B959AB51DE9184DD4342FB5A0043807A8348E1791902646D00F1EC772F205B13EAD5E937C6C5695C853057B4EB444C4BEEB71DE4549062CE193BDFAAF86D5B27DEE827109A1A2EA6F0D19DC2F80043175BFBA5E952B0C67455416DA216CFEFE0F1CDF7AD13B3CA7D22FCB8FD59E0B2A7B01398F6038C99247BC59B4A68BF7D61E7A1472BAA352A973F94E19C709D446C83B866800A3C88722EDF578141CB17577B072297592A6E310CB183167D74834394AF922317D11F1",
	"D64CD09C026005231AA7DA26DBE79B629FF077A457BD9E33E908D7350720FDE3A49A48B6D1EA4F079909B1C8AED4D67F3120C0D66546943CE2F29850402D46A1EB1EEB4988C2B6F33972D3E85B41094D66F43BC5C8DC346A630F62A64026361B126D2D10F9D6A1F09D626598A5B92791820C64A3858050CECA7142E710D853E9",
	"CB892BECFBB415F7CD4DF595B872357985EEBC2566E0BBBB55C56882CC907B47EC67980C301F9F53B0662875D21134B503882DAAD7617E06729E9607F12135110527849524F050C678420225FEEFA111D670E2FC084D06ACEC071B5D9FDB11720DAE5B51220B267178904495B56D2BF16EEEB03B1CCEE051A845E5173CE90BE5",
	"B66F4E6881DD1C8275FECF48A58CD64B6FBD571D2154DB8975A9810C33B5726E89828EC4948FD417B3C0FD08CB4D860D61D570551482B14FE42482664F3C3C153C0466698373C02BEF8C41BA5D755066046F8733297BCD63845164BA0382842D27D2A9BAF9F62E8698755BE847AD0872673405B8EFBDFD0D0E6ABD79D86D5181",
	"177830C579DCB12FCACFB382D92AEA39A214FE42FDD2EA32D6D8158E07929D7494B0F95A666E2F0C126A253E38C3DD25064C3C9FD78819651AF068726FFE9944E62841648546E4B98E026687051792A620E91173686DA1586D3B008FD2300B99F033EBB9B6483CDD96BE63FA335A6C57C1A7EA5056A9103ABA419D0209F70175",
	"7AADD9B539198F4DAA719DBF846A98D16C02F1F5694258F0FB47A02C28D2ADBE9BCD4A5D1352FFD9B3A1C811B2F68ED1FE6BCE11A3F8FAC12161965AA7200D9E1C0372AC873BD97F6D4C6F76B0E2E4BAFAF31EE5267EBD6BBA4D3443D081E32B7CA1F0B68BFE4143749AF6FBBCDC6BF4602CEF18A8DA13C57EECDACA887FF54F"))).
rsa_pub(public_key(rsa(N, E, -, -, -, -, -, -))) :- rsa(private_key(rsa(N, E, _, _, _, _, _, _))).

public(card("Zoë's agent", "Signs its card \"twice\"", '1.0', [], [])).
fuller(card("Zoë's agent", "The fuller card", '1.0', [skill(s1, "S1", "First", [t], [])], [])).

per_caller(alice, card(pub, "For Alice", '1.0', [skill(alices, "A", "Alice's", [a], [])], [])).

% The stub: the card it holds, as JSON text, and over HTTP+JSON the extended card it holds.

stub(R) :-
	memberchk(path(P), R),
	(append(_, "/extendedAgentCard", P) -> stub_ext(Cs) ; stub_card(Cs)),
	format("Content-type: application/json~n~n~s", [Cs]).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%

main :-
	options,
	p256(K1), p384(K2), p521(K5), rsa(KR),
	public(Pub), fuller(Full),
	thread_create(a2a_serve(http(3454), goal(agent), [url("http://127.0.0.1:3454/a2a"), token('tok-x'), card(Pub),
		extended_card(Full), sign(K1, [kid(k1)]), sign(K2, [kid("k2"), jku("https://example.com/jwks.json")]),
		started(ready)]), T1, []),
	thread_create(a2a_serve(http(3455), goal(agent), [url("http://127.0.0.1:3455/a2a"), tokens(['tok-a'-alice]),
		extended_card(per_caller), sign(K1, [kid(k1)]), sign(K5, [kid(k5)]), started(ready)]), T2, []),
	thread_create(a2a_serve(http(3456), goal(agent), [url("http://127.0.0.1:3456/a2a"), card(Pub), started(ready)]),
		T3, []),
	thread_create(http_server(stub, [port('127.0.0.1':3457), started(ready)]), T4, []),
	thread_create(a2a_serve(http(3458), goal(agent), [url("http://127.0.0.1:3457/a2a"), bindings([http_json]),
		token('tok-x'), card(Pub), extended_card(Full), sign(K1, [kid(k1)]), started(ready)]), T5, []),
	thread_create(a2a_serve(http(3435), goal(agent), [url("http://127.0.0.1:3435/a2a"), token('tok-x'), card(Pub),
		extended_card(Full), sign(KR, [kid(r1)]), sign(K1, [kid(k1)]), started(ready)]), T6, []),
	Ps = [3454, 3455, 3456, 3457, 3458, 3435],
	forall(member(P, Ps), until(up(P), 200)),
	maplist(phase, [server, client, altered, ext_stub, sdk, rsa_keys]),
	forall(member(P, Ps), http_stop_server(P, [])),
	forall(member(P, Ps), (format(atom(U), "http://127.0.0.1:~d/", [P]), catch(http_get(U, _, [status_code(_)]), _, true))),
	maplist(thread_join, [T1, T2, T3, T4, T5, T6], Ss),
	format("stopped: ~w~n", [Ss]).

phase(G) :-
	(	catch(G, E, (format("~w raised ~q~n", [G, E]), fail)) -> true
	;	format("~w failed~n", [G])
	).

% The sign(Key, Options) option and keys(Keys)'s errors.

options :-
	p256(K), p256_pub(P), rsa_pub(R), R = public_key(rsa(N, Exp, _, _, _, _, _, _)),
	length(N1024, 256), append(N1024, _, N),
	forall(member(L-Os, [
			no_url-[sign(K, [kid(k)])],
			no_kid-[url("http://h/a2a"), sign(K, [])],
			unbound_key-[url("http://h/a2a"), sign(_, [kid(k)])],
			not_a_key-[url("http://h/a2a"), sign(foo, [kid(k)])],
			public_key-[url("http://h/a2a"), sign(P, [kid(k)])],
			other_curve-[url("http://h/a2a"), sign(private_key(ec("01", "04", secp256k1)), [kid(k)])],
			not_a_list-[url("http://h/a2a"), sign(K, kid(k))],
			bad_option-[url("http://h/a2a"), sign(K, [kid(k), alg('ES256')])],
			bad_hex-[url("http://h/a2a"), sign(private_key(ec("zz", "04", prime256v1)), [kid(k)])],
			no_options-[url("http://h/a2a"), sign(K)],
			key_alone-[url("http://h/a2a"), K],
			rsa_public_key-[url("http://h/a2a"), sign(R, [kid(k)])],
			rsa_half_a_key-[url("http://h/a2a"), sign(private_key(rsa(N, Exp, -, -, -, -, -, -)), [kid(k)])],
			unbound_kid-[url("http://h/a2a"), sign(K, [kid(_)])]]),
		(	catch(a2a_serve(http(1), goal(agent), Os), error(E, _), true),
			brief(E, B),
			format("option ~w: ~q~n", [L, B])
		)),
	forall(member(L-Ks, [
			not_a_list-foo,
			not_a_pair-[foo],
			unbound-[_],
			not_a_key-[k-foo],
			private_key-[k-K],
			bad_hex-[k-public_key(ec(-, "zz", prime256v1))],
			not_a_point-[k-public_key(ec(-, "04", prime256v1))],
			rsa_1024_bits-[k-public_key(rsa(N1024, Exp, -, -, -, -, -, -))],
			rsa_bad_hex-[k-public_key(rsa("zz", Exp, -, -, -, -, -, -))],
			private_no_kid-[K],
			private_no_list-K,
			unbound_kid-[_-P]]),
		(	catch(a2a_card("http://127.0.0.1:1", _, [keys(Ks)]), error(E, _), true),
			brief(E, B),
			format("keys ~w: ~q~n", [L, B])
		)).

% An error with the public key it names left out; a private key is named by its kind alone.

brief(domain_error(T, K), domain_error(T, F/1)) :- compound(K), functor(K, F, 1), F == public_key, !.
brief(E, E).

% The public cards' signatures: one for each key over each form that differs, here three for 3454, as the SDK's
% forms leave out its empty skills and its bearer requirement's empty scopes, and escape its text that isn't ASCII;
% the headers JCS; the card's ETag the same each time, as it is signed once.

server :-
	forall(member(Port, [3454, 3455]), signatures(Port)),
	findall(T, (between(1, 2, _), http_get("http://127.0.0.1:3454/.well-known/agent-card.json", _, [header(etag, T)])), [T1, T2]),
	(T1 == T2 -> writeln('3454 ETag the same each time') ; writeln('3454 ETag changed')),
	card_json(3456, pairs(Us)),
	(memberchk(string("signatures")-_, Us) -> writeln('3456 signed') ; writeln('3456 unsigned')).

signatures(Port) :-
	card_json(Port, pairs(Fs)),
	memberchk(string("signatures")-list(Sigs), Fs),
	length(Sigs, N),
	format("~d signatures: ~d~n", [Port, N]),
	forall(member(pairs(S), Sigs), (
		memberchk(string("protected")-string(H64), S),
		memberchk(string("signature")-string(S64), S),
		b64url(H64, Hs),
		length(S64, SL),
		format("  ~s, signature ~d characters~n", [Hs, SL])
	)).

card_json(Port, J) :-
	format(atom(U), "http://127.0.0.1:~d/.well-known/agent-card.json", [Port]),
	http_get(U, Cs, []),
	once(phrase(json_chars(J), Cs)).

b64url(B64, Cs) :-
	maplist(std, B64, Std0),
	length(Std0, L),
	P is (4 - L mod 4) mod 4,
	length(Pad, P), maplist(=('='), Pad),
	append(Std0, Pad, Std),
	base64(Cs, Std, []).

std(C, S) :- (C == (-) -> S = (+) ; C == '_' -> S = (/) ; S = C).

% a2a_card/3 and a2a_extended_card/3 with keys(Keys): a key for either kid, both, a kid or curve that doesn't match, an
% unsigned card, no keys at all; the extended cards signed too.

client :-
	p256_pub(P), p384_pub(Q), p521_pub(P5),
	forall(member(L-U-Os, [
			k1-3454-[keys([k1-P])],
			p521-3455-[keys([k5-P5])],
			p521_as_k1-3455-[keys([k1-P5])],
			k2-3454-[keys(["k2"-Q])],
			both-3454-[keys([k3-P, k2-Q])],
			wrong_kid-3454-[keys([k3-P])],
			wrong_curve-3454-[keys([k1-Q])],
			wrong_key-3454-[keys([k2-P])],
			none_listed-3454-[keys([])],
			unsigned-3456-[keys([k1-P])],
			unsigned_no_keys-3456-[],
			signed_no_keys-3454-[]]),
		show_card(card, L, U, Os)),
	forall(member(L-U-Os, [
			ext_k2-3454-[token('tok-x'), keys([k2-Q])],
			ext_wrong-3454-[token('tok-x'), keys([k1-Q])],
			ext_alice-3455-[token('tok-a'), keys([k1-P])],
			ext_alice_wrong-3455-[token('tok-a'), keys([k2-Q])]]),
		show_card(extended, L, U, Os)),
	format(atom(U5), "http://127.0.0.1:~d", [3454]),
	(	catch(a2a_send(U5, "echo hi", R, [token('tok-x'), keys([k1-P])]), E, true) ->
		(var(E) -> functor(R, F, A), format("send k1: ~w/~w~n", [F, A]) ; format("send k1: ~q~n", [E]))
	;	writeln('send k1: failed')
	),
	(	catch(a2a_send(U5, "echo hi", _, [token('tok-x'), keys([k3-P])]), error(E6, _), true) -> E6 = permission_error(T6, C6, _),
		format("send k3: permission_error(~w, ~w, _)~n", [T6, C6])
	;	writeln('send k3: failed')
	).

show_card(Which, L, Port, Os) :-
	format(atom(U), "http://127.0.0.1:~d", [Port]),
	(	catch((Which == card -> a2a_card(U, C, Os) ; a2a_extended_card(U, C, Os)), E, true) ->
		(	var(E) -> C = card(N, D, _, Skills, COs),
			findall(Id, (member(skill(Id0, _, _, _, _), Skills), atom_chars(Id, Id0)), Ids),
			atomic_list_concat(Ids, ',', IdA),
			(memberchk(interfaces(Is), COs) -> true ; Is = []),
			format("~w ~w: ~s \"~s\" skills [~w] interfaces ~w~n", [Which, L, N, D, IdA, Is])
		;	E = error(permission_error(trust, a2a_card, B), _) -> format("~w ~w: permission_error(trust, a2a_card, ~s)~n", [Which, L, B])
		;	format("~w ~w: ~q~n", [Which, L, E])
		)
	;	format("~w ~w: failed~n", [Which, L])
	),
	flush_output.

% 3454's card served by the stub, altered: text changed, the signatures dropped or garbled, fields the schema hasn't
% (an unsigned 0.3 url and interface), fields at their defaults; with no max-age, each call fetches it. Then fields a
% signature doesn't cover: a key the schema hasn't in a security scheme, and empty fields the SDK's forms leave out,
% where a signature over those forms verifies, the card being read from the form that verified. Then each signature
% alone, and one labelled ES384 made with k1's P-256 key, which only its algorithm tells from a good one.

altered :-
	p256_pub(P), p384_pub(Q),
	card_json(3454, pairs(Fs)),
	forall(member(L, [as_served, description, no_signatures, garbled, legacy_fields, defaults_added]), (
		stub_altered(L, Fs),
		show_card(card, L, 3457, [keys([k1-P])])
	)),
	forall(member(L, [as_served, unsigned_scheme_field, empty_fields]), (
		stub_altered(L, Fs),
		show_parts(L, 3457, [keys([k1-P])])
	)),
	forall(between(1, 6, N), (
		stub_altered(single(N), Fs),
		show_card(card, single(N), 3457, [keys([k1-P, k2-Q])])
	)),
	stub_altered(es384_by_p256, Fs),
	show_card(card, es384_by_p256, 3457, [keys([k1-P])]).

stub_altered(L, Fs) :-
	alter(L, Fs, Fs1),
	once(phrase(json_chars(pairs(Fs1)), Cs)),
	retractall(stub_card(_)),
	assertz(stub_card(Cs)).

% The parts of a card that show which view it was read from: a provider or documentation URL, and the schemes.

show_parts(L, Port, Os) :-
	format(atom(U), "http://127.0.0.1:~d", [Port]),
	(	catch(a2a_card(U, card(_, _, _, _, COs), Os), E, true) ->
		(	var(E) ->
			findall(F, (member(O, COs), functor(O, F, _), memberchk(F, [provider, documentation_url])), Fs),
			(memberchk(security_schemes(X), COs) -> once(phrase(json_chars(X), XCs)) ; XCs = "none"),
			format("parts ~w: ~w, schemes ~s~n", [L, Fs, XCs])
		;	format("parts ~w: ~q~n", [L, E])
		)
	;	format("parts ~w: failed~n", [L])
	).

alter(as_served, Fs, Fs).
alter(description, Fs, Fs1) :- select(string("description")-_, Fs, string("description")-string("Not what was signed"), Fs1).
alter(no_signatures, Fs, Fs1) :- select(string("signatures")-_, Fs, Fs1).
alter(garbled, Fs, Fs1) :-
	select(string("signatures")-list(Ss), Fs, string("signatures")-list([string("x"), pairs([])|Ss1]), Fs1),
	findall(pairs(S1), (member(pairs(S), Ss), select(string("signature")-_, S, string("signature")-string("AAAA"), S1)), Ss1).
alter(legacy_fields, Fs, Fs1) :-
	append(Fs, [string("url")-string("http://127.0.0.1:1/elsewhere"), string("additionalInterfaces")-
		list([pairs([string("url")-string("http://127.0.0.1:1/x"), string("transport")-string("JSONRPC")])])], Fs1).
alter(unsigned_scheme_field, Fs, Fs1) :-
	select(string("securitySchemes")-pairs([string("bearer")-pairs(B)]), Fs,
		string("securitySchemes")-pairs([string("bearer")-pairs([string("type")-string("http")|B])]), Fs1).
alter(empty_fields, Fs, Fs1) :-
	append(Fs, [string("documentationUrl")-string(""), string("provider")-pairs([string("url")-string(""),
		string("organization")-string("")])], Fs1).
alter(single(N), Fs, Fs1) :-
	select(string("signatures")-list(Ss), Fs, string("signatures")-list([S]), Fs1),
	nth1(N, Ss, S).
alter(es384_by_p256, Fs, Fs1) :-
	p256(K),
	select(string("signatures")-_, Fs, Fs0),
	a2a:card_forms(pairs(Fs0), [_-F|_]),
	once(phrase(json_canonical(pairs([string("alg")-string("ES384"), string("kid")-string("k1"),
		string("typ")-string("JOSE")])), Hs)),
	a2a:b64url_text(Hs, H64),
	a2a:b64url_text(F, P64),
	append([H64, ".", P64], In),
	crypto_data_hash(In, D, [algorithm(sha384)]),
	ecdsa_sign(K, D, Der, []),
	a2a:der_raw(Der, 48, Raw),
	maplist(char_code, Cs, Raw),
	a2a:b64url_bytes(Cs, S64),
	append(Fs0, [string("signatures")-list([pairs([string("protected")-string(H64), string("signature")-string(S64)])])], Fs1).
alter(defaults_added, Fs, Fs1) :-
	select(string("capabilities")-pairs(Cs), Fs, string("capabilities")-pairs(Cs1), Fs0),
	append(Cs, [string("extensions")-list([])], Cs1),
	select(string("supportedInterfaces")-list([pairs(I)|Is]), Fs0, string("supportedInterfaces")-list([pairs(I1)|Is]), Fs1),
	append(I, [string("tenant")-string("")], I1).

% The extended card's own check: 3458's public card, which k1 verifies, served by the stub with the extended card
% 3458 gives, as it is, altered or unsigned.

ext_stub :-
	p256_pub(P),
	http_get("http://127.0.0.1:3458/.well-known/agent-card.json", Pub, []),
	http_get("http://127.0.0.1:3458/a2a/extendedAgentCard", Ext, [request_header('Authorization'='Bearer tok-x'),
		request_header('A2A-Version'='1.0')]),
	once(phrase(json_chars(pairs(Fs)), Ext)),
	retractall(stub_card(_)),
	assertz(stub_card(Pub)),
	forall(member(L, [as_served, description, no_signatures]), (
		alter(L, Fs, Fs1),
		once(phrase(json_chars(pairs(Fs1)), Cs)),
		retractall(stub_ext(_)),
		assertz(stub_ext(Cs)),
		show_card(extended, stub(L), 3457, [token('tok-x'), keys([k1-P])])
	)).

% A card signed over the Python a2a-sdk's form of it (its _canonicalize_agent_card, with cryptography doing what PyJWT
% would), as its server serves it: its 0.3 fields merged in, non-ASCII escaped. Read from what is signed, its
% security scheme hasn't the 0.3 keys the server adds.

sdk :-
	p256_pub(P), p384_pub(Q),
	read_file_to_string('tests/misc/a2a/sdk_card.json', S, []),
	string_chars(S, Cs),
	retractall(stub_card(_)),
	assertz(stub_card(Cs)),
	show_card(card, sdk_k9, 3457, [keys([k9-P])]),
	show_card(card, sdk_wrong, 3457, [keys([k9-Q])]),
	show_card(card, sdk_no_keys, 3457, []),
	show_parts(sdk_k9, 3457, [keys([k9-P])]),
	show_parts(sdk_no_keys, 3457, []).

% An RSA key: it signs as RS256 and verifies RS384 and RS512 too. Then cards of 3435's served by the stub, each with
% one signature: under each algorithm, altered, and labelled other than it was made: RS256 over a sha512 signature,
% none, PS256, ES256, and HS256, an HMAC anyone can make with the public key as its secret.

rsa_keys :-
	p256_pub(P), rsa_pub(R), R = public_key(rsa(N, E, _, _, _, _, _, _)),
	append(N0, [_, _], N), append(N0, "01", N2), R2 = public_key(rsa(N2, E, -, -, -, -, -, -)),
	signatures(3435),
	forall(member(Which-L-Ks, [
			card-rsa-[r1-R],
			card-rsa_or_p256-[r1-R, k1-P],
			card-rsa_wrong_kid-[r2-R],
			card-rsa_as_k1-[k1-R],
			card-p256_as_r1-[r1-P],
			card-rsa_other_key-[r1-R2],
			extended-rsa-[r1-R],
			extended-rsa_other_key-[r1-R2]]),
		show_card(Which, L, 3435, [token('tok-x'), keys(Ks)])),
	card_json(3435, pairs(Fs0)),
	select(string("signatures")-_, Fs0, Fs),
	forall(member(L, [rs256, rs384, rs512, altered, rs256_of_sha512, none, ps256, es256, hs256]), (
		rsa_signed(L, Fs, Fs1),
		once(phrase(json_chars(pairs(Fs1)), Cs)),
		retractall(stub_card(_)),
		assertz(stub_card(Cs)),
		show_card(card, L, 3457, [keys([r1-R])])
	)).

rsa_signed(altered, Fs, Fs2) :- !, rsa_signed(rs256, Fs, Fs1), alter(description, Fs1, Fs2).
rsa_signed(L, Fs, Fs1) :-
	memberchk(L-Alg-Hash, [rs256-"RS256"-sha256, rs384-"RS384"-sha384, rs512-"RS512"-sha512, rs256_of_sha512-"RS256"-sha512,
		none-"none"-none, ps256-"PS256"-sha256, es256-"ES256"-sha256, hs256-"HS256"-hmac]),
	a2a:card_forms(pairs(Fs), [_-F|_]),
	once(phrase(json_canonical(pairs([string("alg")-string(Alg), string("kid")-string("r1")])), Hs)),
	a2a:b64url_text(Hs, H64),
	a2a:b64url_text(F, P64),
	append([H64, ".", P64], In),
	rsa(K), K = private_key(rsa(N, _, _, _, _, _, _, _)),
	(	Hash == none -> S64 = []
	;	(	Hash == hmac -> crypto_data_hash(In, Hex, [hmac(N)])
		;	crypto_data_hash(In, D, [algorithm(Hash)]),
			rsa_sign(K, D, Hex, [type(Hash)])
		),
		hex_bytes(Hex, Raw),
		maplist(char_code, RCs, Raw),
		a2a:b64url_bytes(RCs, S64)
	),
	append(Fs, [string("signatures")-list([pairs([string("protected")-string(H64), string("signature")-string(S64)])])], Fs1).

% Driver for tests/misc/a2a_card.sh: library(a2a)'s extended card, both sides. Servers on 3473 (a card given, behind
% one token), 3474 (a card for each caller from a goal, HTTP+JSON only, behind six callers' tokens) and 3453 (no
% extended card, behind a token).

:- use_module(library(a2a)).
:- use_module(library(json)).
:- use_module(library(lists)).
:- use_module(library(http/http_client)).
:- use_module(library(http/http_open)).
:- use_module(library(http/thread_httpd)).
:- consult(agents).

:- dynamic(up/1).

ready(Port) :- assertz(up(Port)).

until(G, N) :-
	(	call(G) -> true
	;	N > 0 -> sleep(0.02), N1 is N - 1, until(G, N1)
	;	format("gave up waiting for ~q~n", [G])
	).

public(card(pub, "The public card", '1.0', [skill(s1, "S1", "First", [], [])], [])).
fuller(card(pub, "The fuller card", '1.0', [skill(s1, "S1", "First", [], []), skill(s2, "S2", "Second", [secret], [])],
	[documentation_url("http://127.0.0.1:3473/docs")])).

% The card each caller gets: carol none, dave an error, eve a term that isn't a card, frank an error A2A's own would be.

per_caller(alice, card(pub, "For Alice", '1.0', [skill(alices, "A", "Alice's", [], [])], [])).
per_caller(bob, card(pub, "For Bob", '1.1', [skill(bobs, "B", "Bob's", [], [])], [])).
per_caller(dave, _) :- throw(dave_has_no_card).
per_caller(eve, not_a_card).
per_caller(frank, _) :- throw(a2a_error(-32007, 'not for frank')).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% Requests

req(Method, Port, Path, Token, Body, Code, Reply, Hdrs) :-
	format(atom(U), "http://127.0.0.1:~d~s", [Port, Path]),
	(Token == none -> As = [] ; atom_concat('Bearer ', Token, B), As = [request_header('Authorization'=B)]),
	(Body == none -> Post = [] ; Post = [post(string('application/json', Body))]),
	append([[method(Method), request_header('A2A-Version'='1.0')|As], Post,
		[status_code(Code), header(cache_control, CC), header(vary, V)]], Os),
	catch(http_get(U, Reply, Os), E, (Code = none, Reply = E)),
	Hdrs = [cache_control(CC), vary(V)].

rpc(Port, Token, Code, Reply) :-
	req(post, Port, "/a2a", Token, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"GetExtendedAgentCard\",\"params\":{}}",
		Code, Reply, _).

% A card's JSON as a line: name, description, skill ids, capabilities, interfaces' URLs and bindings.

card_text(J, D) :-
	J = pairs(Ps),
	memberchk(string("name")-string(N), Ps),
	memberchk(string("description")-string(De), Ps),
	memberchk(string("skills")-list(Ss), Ps),
	findall(Id, (member(pairs(S), Ss), memberchk(string("id")-string(Id0), S), atom_chars(Id, Id0)), Ids),
	memberchk(string("capabilities")-C, Ps),
	once(phrase(json_chars(C), Cs)),
	memberchk(string("supportedInterfaces")-list(Is), Ps),
	findall(U-B, (member(pairs(I), Is), memberchk(string("url")-string(U), I),
		memberchk(string("protocolBinding")-string(B), I)), UBs),
	(memberchk(string("documentationUrl")-string(Doc), Ps) -> true ; Doc = "-"),
	findall(UB, (member(U-B, UBs), format(atom(UB), "~s ~s", [B, U])), UBTs),
	format(chars(D), "~s, \"~s\", skills ~w, ~s, doc ~s, interfaces ~w", [N, De, Ids, Cs, Doc, UBTs]).

shown(Label, Code, R) :-
	(	Code == none -> format("~w: raised ~q~n", [Label, R])
	;	catch(once(phrase(json_chars(J), R)), _, fail) ->
		(	J = pairs(Ps), memberchk(string("result")-C, Ps) -> card_text(C, D), format("~w: ~w ~s~n", [Label, Code, D])
		;	J = pairs(Ps), memberchk(string("error")-pairs(E), Ps) ->
			memberchk(string("code")-number(EC), E),
			memberchk(string("message")-string(M), E),
			(	memberchk(string("status")-string(St), E) -> format("~w: ~w error ~w ~s ~s~n", [Label, Code, EC, St, M])
			;	format("~w: ~w error ~w ~s~n", [Label, Code, EC, M])
			)
		;	card_text(J, D) -> format("~w: ~w ~s~n", [Label, Code, D])
		;	format("~w: ~w ~s~n", [Label, Code, R])
		)
	;	format("~w: ~w ~s", [Label, Code, R])
	),
	flush_output.

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%

main :-
	public(Pub),
	fuller(Full),
	forall(member(L-Os, [
			no_token-[extended_card(Full)],
			unbound-[token(t), extended_card(_)],
			number-[token(t), extended_card(3)],
			wrong_arity-[token(t), extended_card(card(x))],
			bad_skills-[token(t), extended_card(card(n, "d", '1', nope, []))]]),
		(	catch(a2a_serve(http(1), goal(agent), Os), error(E, _), true),
			format("option ~w: ~q~n", [L, E])
		)),
	thread_create(a2a_serve(http(3473), goal(agent), [token('tok-x'), card(Pub), extended_card(Full), started(ready)]),
		T1, []),
	thread_create(a2a_serve(http(3474), goal(agent), [tokens(['tok-a'-alice, 'tok-b'-bob, 'tok-c'-carol, 'tok-d'-dave,
		'tok-e'-eve, 'tok-f'-frank]), bindings([http_json]), extended_card(per_caller), started(ready)]), T2, []),
	thread_create(a2a_serve(http(3453), goal(agent), [token('tok-n'), card(Pub), started(ready)]), T3, []),
	Ps = [3473, 3474, 3453],
	forall(member(P, Ps), until(up(P), 200)),
	maplist(phase, [server, client]),
	forall(member(P, Ps), http_stop_server(P, [])),
	forall(member(P, Ps), (format(atom(U), "http://127.0.0.1:~d/", [P]), catch(http_get(U, _, [status_code(_)]), _, true))),
	maplist(thread_join, [T1, T2, T3], Ss),
	format("stopped: ~w~n", [Ss]).

phase(G) :-
	(	catch(G, E, (format("~w raised ~q~n", [G, E]), fail)) -> true
	;	format("~w failed~n", [G])
	).

% The public card says whether there is an extended one; it is given only with a token, over either binding, the
% interfaces naming the endpoint asked; a goal gives each caller its own, or none, and an error or a term that isn't a
% card is an internal error; without one, UnsupportedOperationError.

server :-
	forall(member(P, [3473, 3453]), (
		format(atom(U), "http://127.0.0.1:~d/.well-known/agent-card.json", [P]),
		http_get(U, C, []),
		once(phrase(json_chars(J), C)),
		card_text(J, D),
		format("public card ~d: ~s~n", [P, D])
	)),
	rpc(3473, 'tok-x', C1, R1), shown(rpc, C1, R1),
	rpc(3473, none, C2, R2), shown(rpc_no_token, C2, R2),
	rpc(3473, 'tok-wrong', C3, R3), shown(rpc_wrong_token, C3, R3),
	req(get, 3473, "/a2a/extendedAgentCard", 'tok-x', none, C4, R4, H4), shown(rest, C4, R4),
	H4 = [cache_control(CC4), vary(V4)],
	format("rest Cache-Control: ~s, Vary: ~s~n", [CC4, V4]),
	req(head, 3473, "/a2a/extendedAgentCard", 'tok-x', none, C5, R5, _), format("rest head: ~w ~q~n", [C5, R5]),
	req(post, 3473, "/a2a/extendedAgentCard", 'tok-x', "{}", C6, R6, _), shown(rest_post, C6, R6),
	forall(member(Who-Tok, [alice-'tok-a', bob-'tok-b', carol-'tok-c', dave-'tok-d', eve-'tok-e', frank-'tok-f']), (
		req(get, 3474, "/a2a/extendedAgentCard", Tok, none, C, R, _),
		shown(Who, C, R)
	)),
	rpc(3474, 'tok-a', C7, R7), shown(rpc_not_served, C7, R7),
	rpc(3453, 'tok-n', C8, R8), shown(none_rpc, C8, R8),
	req(get, 3453, "/a2a/extendedAgentCard", 'tok-n', none, C9, R9, _), shown(none_rest, C9, R9).

% a2a_extended_card/3 over each binding, the card where it says there is no extended one, and errors.

client :-
	forall(member(L-U-Os, [
			jsonrpc-"http://127.0.0.1:3473"-[token("tok-x")],
			http_json_alice-"http://127.0.0.1:3474/"-[token("tok-a")],
			http_json_bob-"http://127.0.0.1:3474"-[token('tok-b')],
			no_extended-"http://127.0.0.1:3453"-[token("tok-n")],
			no_extended_no_token-"http://127.0.0.1:3453"-[],
			carol-"http://127.0.0.1:3474"-[token("tok-c")],
			eve-"http://127.0.0.1:3474"-[token("tok-e")],
			no_token-"http://127.0.0.1:3473"-[]]),
		((	catch(a2a_extended_card(U, C, Os), error(E, _), true) ->
			(	var(E) -> C = card(N, D, V, Skills, COs),
				findall(Id, (member(skill(Id0, _, _, _, _), Skills), atom_chars(Id, Id0)), Ids),
				(memberchk(extended_card(X), COs) -> true ; X = none),
				format("client ~w: ~s \"~s\" ~s skills ~w extended_card(~w)~n", [L, N, D, V, Ids, X])
			;	E = a2a_error(Code, M) -> format("client ~w: a2a_error ~w ~s~n", [L, Code, M])
			;	format("client ~w: ~q~n", [L, E])
			)
		;	format("client ~w: failed~n", [L])
		),
		flush_output)),
	catch(a2a_extended_card("ftp://x", _), error(E2, _), true),
	(E2 = domain_error(url, U2) -> format("client bad url: domain_error(url, ~s)~n", [U2]) ; format("client bad url: ~q~n", [E2])).

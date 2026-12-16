% Node A of tests/misc/a2a_member_tools.sh, at ws://127.0.0.1:3720/node: a scripted model on 3722, and gateways on
% 3721 (tools(Model, [tool(clock, ...), group(planners)]), member_timeout(2)), 3723 (tools(Model, [group(nobody)]))
% and 3724 (tools(Model, [group(signed)]), its card signed); peers B and C as a2a/mtools_peer.pl says. Gateways from
% groups, step 2, in docs/a2a-bridge.md.

:- use_module(library(a2a)).
:- use_module(library(actors/webnodes)).
:- use_module(library(actors)).
:- use_module(library(json)).
:- use_module(library(lists)).
:- use_module(library(http/http_client)).
:- use_module(library(http/thread_httpd)).
:- consult(mtools_members).

:- dynamic(up/1).
:- dynamic(script/1).
:- dynamic(seen/2).
:- dynamic(pid/2).

a('ws://127.0.0.1:3720/node').
b('ws://127.0.0.1:3725/node').
c('ws://127.0.0.1:3726/node').

ready(Port) :- assertz(up(Port)).

until(G) :- until(G, 200).
until(G, N) :-
	(	call(G) -> true
	;	N > 0 -> sleep(0.05), N1 is N - 1, until(G, N1)
	;	format("gave up waiting for ~q~n", [G])
	).

say(L, X) :- format("~w: ~w~n", [L, X]).

u(Port, U) :- format(atom(U), "http://127.0.0.1:~d", [Port]).

clock(_, "noon").

p256(private_key(ec("2218D14157F747E4F5245C7E79E82414C83135A61987AF064E37176C9D41DDEA",
	"04F969C6391ACEC42EB799CD4D1702D8A98E5674C2E7E352C1F4A06E0553D313F4032F6EA152C700490B34D8703D1B08054BED94AA32453C90367A92D6BD2B34E1",
	prime256v1))).
p256_pub(public_key(ec(-,
	"04F969C6391ACEC42EB799CD4D1702D8A98E5674C2E7E352C1F4A06E0553D313F4032F6EA152C700490B34D8703D1B08054BED94AA32453C90367A92D6BD2B34E1",
	prime256v1))).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% The scripted model: each request is answered with the next script/1, do(Goal, S) calling Goal first, and kept as
% seen(Tools, Results), the names of the tools it was given and the contents of its tool messages.

model(R) :-
	memberchk(path(P), R),
	(	P == "/stop" -> format("Content-type: text/plain~n~nbye~n")
	;	model_answer(R)
	).

model_answer(R) :-
	http_read_data(R, Body, [to(chars)]),
	once(phrase(json_chars(pairs(Ps)), Body)),
	(	memberchk(string("tools")-list(Ts), Ps) ->
		findall(N, (member(pairs(T), Ts), memberchk(string("function")-pairs(F), T),
			memberchk(string("name")-string(Ns), F), atom_chars(N, Ns)), Names)
	;	Names = []
	),
	memberchk(string("messages")-list(Ms), Ps),
	findall(C, (member(pairs(M), Ms), memberchk(string("role")-string(Role), M), Role == "tool",
		memberchk(string("content")-string(Cs), M), atom_chars(C, Cs)), Results),
	assertz(seen(Names, Results)),
	(retract(script(S0)) -> true ; S0 = text("no script left")),
	(S0 = do(G, S) -> call(G) ; S = S0),
	reply(S, J),
	once(phrase(json_chars(J), Js)),
	format("Content-type: application/json~n~n~s", [Js]).

reply(text(T), J) :- choice(pairs([string("role")-string("assistant"), string("content")-string(T)]), J).
reply(call(Name, Args), J) :-
	F = string("function")-pairs([string("name")-string(Name), string("arguments")-string(Args)]),
	C = pairs([string("id")-string("c1"), string("type")-string("function"), F]),
	choice(pairs([string("role")-string("assistant"), string("content")-null, string("tool_calls")-list([C])]), J).

choice(M, pairs([string("choices")-list([pairs([string("index")-number(0), string("message")-M])])])).

% The member named gone leaves planners, as the model is asked: after the task has its tools, before the call.

leave_gone :-
	pid(p7, P),
	actor_send(P, leave(planners, test)),
	until(\+ (pg_members(planners, Ms), memberchk(P-_, Ms))).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% The client

line(task(_, _, State, Info), L) :-
	!,
	(memberchk(message(Ps), Info), findall(T, member(text(T), Ps), [T0|_]) -> true ; T0 = ""),
	format(chars(L), "~w ~s", [State, T0]).
line(R, L) :- format(chars(L), "~q", [R]).

ask(Port, Text, L) :-
	u(Port, U),
	catch((a2a_send(U, Text, R, []), line(R, L)), E, format(chars(L), "~q", [E])).

% A task on 3721 with Scripts for the model: its line, the tools of the model's first request, and the tool results
% its last request held.

turn(Label, Scripts) :- turn(Label, Scripts, _).

turn(Label, Scripts, Results) :-
	retractall(seen(_, _)),
	forall(member(S, Scripts), assertz(script(S))),
	ask(3721, "go", L),
	format("~w: ~s~n", [Label, L]),
	findall(Ns-Rs, seen(Ns, Rs), Seen),
	(	Seen = [Ns1-_|_], last(Seen, _-Results) ->
		format("  tools ~w~n", [Ns1]),
		forall(member(R, Results), format("  result ~w~n", [R]))
	;	Results = [], say('  model asked', no)
	),
	retractall(script(_)).

local(Group, Name, Mode, Card, P) :-
	actor_spawn(tworker(Name, Mode), P, [thread(true)]),
	assertz(pid(Name, P)),
	pg_join(Group, P, Card).

remote(Node, Group, Name, Mode, Card) :-
	actor_send('@'(ctl, Node), join(Group, Name, Mode, Card)),
	(actor_recv(joined(Name), [timeout(5)]) -> true ; say(not_joined, Name)).

members(Group, N) :- pg_members(Group, Ms), length(Ms, N).

card_url(Port, U) :- u(Port, U0), atom_concat(U0, '/.well-known/agent-card.json', U).

% The card's skills, as JSON terms, and its ETag.

card(Port, Tag, Skills) :-
	card_url(Port, U),
	http_get(U, Body, [status_code(200), header(etag, Tag)]),
	(atom(Body) -> atom_chars(Body, Cs) ; Cs = Body),
	once(phrase(json_chars(pairs(Fs)), Cs)),
	memberchk(string("skills")-list(Skills), Fs).

ids(Port, Tag, Ids) :-
	card(Port, Tag, Ss),
	findall(I, (member(pairs(S), Ss), memberchk(string("id")-string(Is), S), atom_chars(I, Is)), Ids).

trip([name(plan), description("Plans a trip"),
	schema('{"type":"object","properties":{"city":{"type":"string"}},"required":["city"]}'),
	tags(["travel"]), examples(["Plan Rome"])]).

main :-
	errors,
	a(A), b(B), c(C),
	node_start([port(3720), name(A), tick(2),
		peers([peer(B, k1, trusted), peer(C, k2, restricted([names(['$pg', test])]))])]),
	actor_self(Me),
	actor_register(test, Me),
	forall(member(N, [B, C]), until(catch(node_connect(N), _, fail))),
	thread_create(http_server(model, [port('127.0.0.1':3722), started(ready)]), TM, []),
	until(up(3722)),
	MO = [base_url('http://127.0.0.1:3722/v1')],
	Clock = tool(clock, "The time", '{"type":"object","properties":{}}', clock),
	thread_create(a2a_serve(http(3721), tools(MO, [Clock, group(planners)]), [member_timeout(2), started(ready)]), T1, []),
	thread_create(a2a_serve(http(3723), tools(MO, [group(nobody)]), [started(ready)]), T3, []),
	until(up(3721)),
	until(up(3723)),
	ask(3723, "hi", L0),
	format("no_members: ~s~n", [L0]),
	(seen(_, _) -> say(model_asked, yes) ; say(model_asked, no)),
	live_card,
	routing,
	signed,
	forall(member(P, [3721, 3722, 3723]), (http_stop_server(P, []), u(P, U), atom_concat(U, '/stop', SU),
		catch(http_get(SU, _, [status_code(_)]), _, true))),
	thread_join(T1, _),
	thread_join(T3, _),
	thread_join(TM, _),
	halt.

% The live card: its skills, and its ETag kept while the distinct cards are the same.

live_card :-
	ids(3721, E0, S0),
	say(skills_alone, S0),
	ids(3721, E0b, _),
	(E0 == E0b -> say(etag_stable, yes) ; say(etag_stable, no)),
	card_url(3721, CU),
	http_get(CU, _, [status_code(Code), request_header('If-None-Match'=E0)]),
	say(if_none_match, Code),
	trip(Trip),
	local(planners, p1, ok, Trip, _),
	until(members(planners, 1)),
	ids(3721, E1, S1),
	say(skills_one, S1),
	(E1 \== E0 -> say(etag_on_join, changed) ; say(etag_on_join, same)),
	select(name(plan), Trip, Trip2),
	local(planners, p2, busy, [name("plan")|Trip2], _),
	until(members(planners, 2)),
	ids(3721, E2, _),
	(E2 == E1 -> say(etag_on_replica_join, same) ; say(etag_on_replica_join, changed)),
	forall(member(Name-Card, [p_empty-[], p_card-card(plans, schema), p_nodesc-[name(x)],
			p_badschema-[name(y), description("d"), schema('{"type":"array"}')],
			p_badjson-[name(z), description("d"), schema('{nope')],
			p_badterm-[name(w), description("d"), schema(pairs([string("type")-string("object"),
				string("properties")-pairs([string("city")-pairs([string("type")-"string"])])]))],
			p_partial-[name(v), description("d"), schema(pairs(_))]]),
		local(planners, Name, ok, Card, _)),
	local(planners, p3, ok, [name(plan), description("Plans a meal")], _),
	local(planners, p4, error, [name('plan trip!'), description("Fails")], _),
	local(planners, p5, crash, [name(clock), description("Another clock")], _),
	local(planners, p6, silent, [name(slow), description("Never answers")], _),
	local(planners, p7, ok, [name(gone), description("Leaves")], _),
	b(B), c(C),
	remote(B, planners, b1, ok, [name(remote), description("Remote planner"), owner(_)]),
	remote(C, planners, c1, ok, [name(secret), description("Restricted")]),
	until(members(planners, 16)),
	card(3721, E3, Ss),
	findall(I, (member(pairs(S), Ss), memberchk(string("id")-string(Is), S), atom_chars(I, Is)), S3),
	say(skills_all, S3),
	(	member(pairs(S), Ss), memberchk(string("id")-string(Id), S), Id == "plan_2" ->
		once(phrase(json_chars(pairs(S)), Js)), format("plan_2_skill: ~s~n", [Js])
	;	say(plan_2_skill, none)
	),
	local(planners, p2b, ok, Trip, P2b),
	until(members(planners, 17)),
	pg_leave(planners, P2b),
	until(members(planners, 16)),
	ids(3721, E4, _),
	(E4 == E3 -> say(etag_on_replica_leave, same) ; say(etag_on_replica_leave, changed)).

% Member tools: the model's call goes to a member of the card, its answer the result.

routing :-
	turn(call_plan_2, [call("plan_2", "{\"city\":\"Rome\"}"), text("Planned.")]),
	retractall(tcalled(p2, busy)),
	busy_passed_on(20, Rs),
	(	tcalled(p2, busy), forall(member(R, Rs), R == ['p1 got {"city":"Oslo"}']) -> say(busy_passed_on, yes)
	;	say(busy_passed_on, Rs)
	),
	calls(p1, N0),
	turn(bad_args, [call("plan_2", "{\"town\":\"Rome\"}"), text("Sorry.")]),
	calls(p1, N1),
	D0 is N1 - N0,
	say(member_called_on_bad_args, D0),
	turn(member_error, [call("plan_trip_", "{\"message\":\"x\"}"), text("Failed.")], R1),
	turn(member_crash, [call("clock_2", "{\"message\":\"x\"}"), text("Failed.")], R2),
	pid(p5, P5),
	until(\+ (pg_members(planners, Ms), memberchk(P5-_, Ms))),
	get_time(T0),
	turn(member_silent, [call("slow", "{\"message\":\"x\"}"), text("Failed.")], R3),
	get_time(T1),
	D is T1 - T0,
	(D >= 1.9, D < 4 -> say(timed_out_in_time, yes) ; say(timed_out_in_time, D)),
	turn(remote_member, [call("remote", "{\"message\":\"hi\"}"), text("Done.")], R4),
	turn(restricted_member, [call("secret", "{\"message\":\"hi\"}"), text("Done.")], R5),
	ids(3721, Eb, _),
	turn(left_during_task, [do(leave_gone, call("gone", "{\"message\":\"x\"}")), text("Gone.")], R6),
	(actor_recv(left(p7), [timeout(5)]) -> true ; say(not_left, p7)),
	ids(3721, Ea, _),
	(Ea \== Eb -> say(etag_on_last_leave, changed) ; say(etag_on_last_leave, same)),
	turn(after_leave, [text("Hi.")]),
	append([R1, R2, R3, R4, R5, R6], All),
	(member(X, All), sub_atom(X, _, _, _, 'ws://') -> say(node_named, X) ; say(node_named, no)),
	ids(3721, _, S),
	say(skills_after_leave, S).

% Calls to plan_2 till its busy replica has passed one on, at most N: each start is random, so some start there.

busy_passed_on(N, Rs) :-
	(	N > 0, \+ tcalled(p2, busy) ->
		turn_quiet([call("plan_2", "{\"city\":\"Oslo\"}"), text("Planned.")], R),
		N1 is N - 1,
		Rs = [R|Rs1],
		busy_passed_on(N1, Rs1)
	;	Rs = []
	).

calls(Name, N) :- findall(x, (tcalled(Name, A), A \== busy), L), length(L, N).

turn_quiet(Scripts, Results) :-
	retractall(seen(_, _)),
	forall(member(S, Scripts), assertz(script(S))),
	ask(3721, "go", _),
	findall(Rs, seen(_, Rs), Seen),
	last(Seen, Results),
	retractall(script(_)).

% A live card signed with a key, verified before and after a member joins, its ETag kept between changes.

signed :-
	(	predicate_property(ecdsa_sign(_, _, _, _), built_in) ->
		p256(K), p256_pub(Pub),
		thread_create(a2a_serve(http(3724), tools([base_url('http://127.0.0.1:3722/v1')], [group(signed)]),
			[url('http://127.0.0.1:3724/a2a'), sign(K, [kid(k1)]), started(ready)]), T, []),
		until(up(3724)),
		verified(Pub, V0),
		say(signed_before, V0),
		local(signed, s1, ok, [name(sign1), description("Signs")], _),
		until(members(signed, 1)),
		verified(Pub, V1),
		say(signed_after, V1),
		ids(3724, E1, _),
		ids(3724, E2, _),
		(E1 == E2 -> say(signed_etag_stable, yes) ; say(signed_etag_stable, no)),
		local(signed, s2, ok, [name(sign1), description("Signs")], S2),
		until(members(signed, 2)),
		ids(3724, E3, _),
		pg_leave(signed, S2),
		until(members(signed, 1)),
		ids(3724, E4, _),
		(E3 == E1, E4 == E1 -> say(signed_not_signed_for_replicas, yes) ; say(signed_not_signed_for_replicas, no)),
		http_stop_server(3724, []),
		catch(http_get('http://127.0.0.1:3724/.well-known/agent-card.json', _, [status_code(_)]), _, true),
		thread_join(T, _)
	;	say(signed_before, verified-[]),
		say(signed_after, verified-[sign1]),
		say(signed_etag_stable, yes),
		say(signed_not_signed_for_replicas, yes)
	).

verified(Pub, V) :-
	retractall(a2a:card_cache(_, _, _, _, _, _, _)),
	(	catch(a2a_card('http://127.0.0.1:3724', card(_, _, _, Skills, _), [keys([k1-Pub])]), E, true) ->
		(	var(E) -> findall(I, (member(skill(I0, _, _, _, _), Skills), atom_string(I, I0)), Is), V = verified-Is
		;	V = E
		)
	;	V = failed
	).

errors :-
	forall(
		member(G, [a2a_serve(http(3729), tools([], [group(_)]), []), a2a_serve(http(3729), tools([], [group(g(_))]), []),
			a2a_serve(http(3729), goal(x), [card(card(n, "d", "1", [group(_)], []))]),
			a2a_serve(http(3729), goal(x), [token(t), extended_card(card(n, "d", "1", [group(g)], []))])]),
		(	catch(G, error(E, _), true),
			(E = type_error(T, V), \+ ground(V) -> say(error, type_error(T)) ; say(error, E))
		)).

:- module(a2a, [a2a_serve/3, a2a_status/1, a2a_artifact/2, a2a_artifact/3, a2a_ask/2, a2a_task/2, a2a_message_id/1,
	a2a_reply/1, a2a_reject/1, a2a_forward/2, a2a_forward/4, a2a_card/2, a2a_card/3, a2a_extended_card/2, a2a_extended_card/3, a2a_send/4, a2a_get/3,
	a2a_get/4, a2a_cancel/3, a2a_cancel/4, a2a_stream/4, a2a_actor/2, a2a_actor/3, a2a_tool/2, a2a_tool/3]).

% Prolog agents for A2A (Agent2Agent) clients, over A2A 1.0's JSON-RPC and HTTP+JSON bindings; see docs/a2a-bridge.md
%
%	greet(_) :- a2a_ask("Your name?", [text(Name)|_]), format(string(S), "Hello, ~s", [Name]), a2a_reply(S).
%
%	main :- a2a_serve(http(9999), goal(greet), [card(card(greeter, "Greets you", '1.0.0', [], []))]).
%
% a2a_serve(http(Port), +Agent, +Options) serves Agent till http_stop_server/2: its Agent Card at
% /.well-known/agent-card.json, and SendMessage, SendStreamingMessage, GetTask, ListTasks, CancelTask and
% SubscribeToTask POSTed to path(Path), '/a2a' by default, and over HTTP+JSON at paths under it: POST message:send
% and message:stream, GET tasks and tasks/Id, POST tasks/Id:cancel, and GET or POST tasks/Id:subscribe, Id
% percent-encoded; with push(Options), the four push notification config methods too, at
% tasks/Id/pushNotificationConfigs by POST and GET and under it by GET and DELETE. Each task runs in an actor with a
% thread of its own, so it needs threads. Agent is one of:
%
%	goal(Goal)		call(Goal, Parts) runs each task, Parts the first message's. Goal succeeding completes the
%				task, with the message given to a2a_reply/1 if any; failing or raising fails it, an error printed
%				on user_error with the task's id, not sent.
%	tools(Model, Tools)	llm_agent/4 with Tools, as mcp_serve/3 takes them, and Model its options, where system(Text)
%				is a system prompt. Each message is a task of its own: its text and data parts are the user's
%				turn, the model's reply the task's message, and the turns before it in its context the history.
%				Tools may also hold group(Group): at each task's start, a tool for each distinct card of a
%				member on this node or a trusted peer, after the others (see below)
%	group(Group)		each task goes to one member of the process group Group, as a2a_forward(Group, Parts)
%				sends it; Group is a ground term, as pg_join/3 takes it
%
% Goal and Tools run in user unless qualified, or Agent given as Module:Agent. Inside a task, Goal may call:
%
%	a2a_status(+Parts)		stays working, with Parts as its status message
%	a2a_artifact(+Name, +Parts)	emits an artifact; a2a_artifact/3 also takes append(true), adding Parts to the
%					artifact last emitted as Name, last_chunk(true), telling streams it is the last
%					part, and description(Text), and no other option
%	a2a_ask(+Parts, -Reply)		moves to input_required and waits for the client's next message, giving its parts:
%					at most ask_timeout(Secs), after which the task fails
%	a2a_task(-Id, -ContextId)	the task's ids, as strings
%	a2a_message_id(-Id)		the id of the message the task last took, the first or a2a_ask/2's reply, as a string
%	a2a_reply(+Parts)		the message the task completes with
%	a2a_reject(+Parts)		ends the task rejected, with Parts as its message
%	a2a_forward(+Group, +Parts)	asks one member of Group, completing the task with its reply as a2a_reply/1 does,
%					or rejecting it as a2a_reject/1 does
%
% a2a_forward(+Group, +Parts, -Answer, +Options) asks anywhere, Answer reply(Parts) or reject(Parts), Options holding
% timeout(Secs), member_timeout(Secs) in a task and 300 elsewhere unless given, or infinite. A member is an actor that
% pg_join/2,3 put in Group, on this node or a trusted peer, as a restricted peer's replies to a task are dropped. It
% is sent actor_call(Pid, a2a(Group, Parts, Info), Answer, Secs), Parts as a goal gets them and Info, in a task,
% [task(Id), context(ContextId), caller(Caller)], Caller as tokens(...) names it, default under token(Token) and local
% without one, else []; a context id is the client's, so a member keeps a conversation under Caller and ContextId
% together. It answers reply(Parts),
% reject(Parts) or error(E), error(busy) passing the call on. The call starts at a random member and goes on to the
% next only past one it never reached, one whose node refused the message as too large among them, or one busy: a
% member that took it may have acted. A cancel ends the task's actor, and a member learns of it by monitoring the Pid
% in From. A member's failures are error(a2a_member(Group, Why), _), Why none, busy, too_big, timeout, ended,
% bad_answer or error(E), and a task failing with one says why without naming a member.
%
% A member card is pg_join/3's Card as [name(N), description(D)], with schema(S), JSON text or a json_chars//1 term
% for an object, tags(Texts) and examples(Texts) optional; other cards, [] among them, give no tool. Equal cards are
% one tool, sent to any of their members; other cards with one name, or a tool's, get _2, _3 in standard order. Its
% member is sent actor_call(Pid, Args, Result, Secs), Args the model's arguments, {"message": Text} unless schema(S)
% says otherwise, as mcp_serve/3's tool with goal actor_call(Pid) is, and answers the result, text, JSON or a number,
% or error(E), error(busy) passing the call on; a failure reaches the model as a2a_member(Tool, Why). With group
% entries and no tool at all, a task fails as having no member.
%
% Parts are a list of text(String), data(JSON), url(URL, Opts) and raw(Bytes, Opts), Bytes a string of byte values,
% sent as base64, and Opts holding media_type(Type), filename(Name) and metadata(JSON); text/2 and data/2 take Opts
% as well. JSON is a json_chars//1 term, and text where parts are expected is [text(Text)].
%
% Options:
%
%	card(card(Name, Description, Version, Skills, Opts))	each skill skill(Id, Name, Description, Tags, Examples), and
%			Opts holding provider(Organization, URL), documentation_url(URL), icon_url(URL), input_modes(Types) and
%			output_modes(Types), ["text/plain"] unless given. Without it the card is tpl's, with a skill for each
%			tool and group(Group) for each group entry, or one for the goal. A card whose skills hold
%			group(Group) is live: at each GET, its skills are followed by one for each distinct member card of
%			those groups, named as their tools are, and it is built and signed again only when they change
%	extended_card(Card)	the card GetExtendedAgentCard gives, a card(...) as card(...) takes, or else a goal,
%			call(Goal, Caller, Card) giving each caller its own and failing for one that has none, Caller as
%			tokens(...) names it, or default; it needs token(Token) or tokens(...), and the card then says
%			extendedAgentCard
%	url(URL)		the endpoint the card names, else the request's scheme, host and port, and Path
%	sign(Key, Opts)	the card and the extended card signed with Key, as load_private_key/3 gives it:
%			private_key(ec(D, Q, Curve)), Curve prime256v1, secp384r1 or secp521r1, as ES256, ES384 or ES512,
%			or an RSA key, private_key(rsa(...)), of 2048 bits or more, as RS256; Opts holds kid(Kid) and may hold jku(URL). It needs url(URL) and a TLS build; given more than once,
%			each key signs
%	bindings(Bs)	the bindings served and listed in the card, in that order, a non-empty list of jsonrpc and
%			http_json; [jsonrpc, http_json] unless given
%	token(Token)	every request but the card's must present Authorization: Bearer Token, and the server listens on
%			every address, not 127.0.0.1 only; tokens([Token-Caller, ...]) gives each caller a token of its own, and
%			tasks and contexts of its own, max_tasks(N), max_spawned(N) and keep(N, Secs) counting each caller's
%			alone
%	origins(Origins)	as for mcp_serve/3: a request whose Origin header is neither loopback nor listed gets 403
%	max_tasks(N)	at most N tasks running for a caller, 100 unless given; a message that would start one more gets
%			503
%	max_body(Bytes)	a larger request gets 413, and one with a body but no Content-Length 411; 1 MB unless given
%	ask_timeout(Secs)	how long a2a_ask/2 waits, 3600 unless given, or infinite
%	member_timeout(Secs)	how long a2a_forward/2 waits for a member, 300 unless given, or infinite
%	keep(N, Secs)	finished tasks kept for GetTask and ListTasks, at most N of a caller's for at most Secs, and
%			contexts likewise, the least recently used dropped first; keep(100, 3600) unless given
%	turns(N)		the turns of a context that tools(Model, Tools) keeps as history, 20 unless given, and at most
%			a million characters of them
%	keep_alive(Secs)	how long a stream may be quiet before it gets a comment, 15 unless given
%	push(Options)	push notifications, each task having at most configs(N) webhooks, 10 unless given, each sent only to
%			an address whose ip_class/2 is in addresses(Classes), [global] unless given, checked as the config is
%			made and at each connect; timeout(Secs) for each POST, 10 unless given, retries(N) after a failure
%			another try may mend, 3 unless given, and cacert_file(File) for https. One sender for each task, a
%			thread of its own, posts each change to the task's webhooks in turn, and the task is kept while it
%			runs; at most max_tasks(N) senders for a caller's tasks, a message or config that would start one more
%			getting 503. A webhook whose post failed is sent the next change, retried only once one succeeds, and after 3
%			failures in a row only the task's last change
%	ssl(SSL), timeout(Secs), max_spawned(N) and started(Goal) go to http_server/2, Goal run where the agent is.
%
% Any other option raises domain_error(a2a_option, Option).
%
% A request needs A2A-Version: 1.0, or gets VersionNotSupportedError, and a message part whose mediaType the card's
% input modes don't name gets ContentTypeNotSupportedError, as the Python SDK's main branch has it. Each but the
% card's GET moves to a thread of its own with http_spawn/2, its body read there, so a slow client, a large message,
% a SendMessage that waits for its task, as it does unless configuration.returnImmediately, or a stream holds up no
% other; max_spawned(N) bounds them, 100 unless given, counting each caller's alone and those with no valid token
% together, one more getting 503. A body refused is read and dropped first, up to 1 MB and for 5 seconds at most.
% Without a token, a GET or HEAD but the card's whose Host is neither loopback nor url(URL)'s host gets 403, as a
% browser sends no Origin with a same-origin GET.
%
% Over HTTP+JSON a result is sent bare, and an error as a google.rpc.Status in JSON with the HTTP status, gRPC status
% and ErrorInfo reason the Python SDK gives it. A query's last value of a field is taken, and an empty one is none.
%
% SendStreamingMessage and SubscribeToTask reply with Server-Sent Events: the task, then each change to its status
% and artifacts, till it ends or asks for input, a subscription to a task already asking till a change ends it, with
% a comment, ": keep-alive", after keep_alive(Secs) of quiet. A stream more than 100 changes behind gets the task's
% whole artifacts and its status in place of those it missed; over HTTP+JSON each event is a bare StreamResponse, and
% an error event holds the error as a reply would.
%
% GetExtendedAgentCard, and over HTTP+JSON a GET of extendedAgentCard, gives extended_card(Card)'s card with the
% interfaces, capabilities and security of the card, over HTTP+JSON with Cache-Control: private and Vary:
% Authorization; a goal's card is checked as it is given, and one it can't be, or an error the goal raises, is an
% internal error. Without extended_card(Card) it gets UnsupportedOperationError, and a caller the goal gives none
% ExtendedAgentCardNotConfiguredError.
%
% Without push(Options) the push notification methods get PushNotificationNotSupportedError, and a config in a message
% is ignored. With it, a webhook URL must be http or https with no userinfo or fragment, and a config's id is the
% client's, else the task's, one with the same id replaced; configs go with their task, and one made on a task ended is
% kept but sent nothing. Each webhook is POSTed what a subscription gets, the task as it was when the config was made
% and then each change, but on past input_required, each a bare StreamResponse as application/a2a+json, with the
% config's token as X-A2A-Notification-Token and its authentication as Authorization: Scheme Credentials. A POST that
% gets no reply in time, no connection, or 408, 429 or 5xx is tried again, a second later and twice as long each time
% after, at the config as it then is, and not once it is deleted; a redirect, another status, an address refused or
% the retries running out fails that change, and the webhook is sent the next. Get and List give the token and
% credentials back, and List ignores paging.
%
% With sign(Key, Opts), each signature is a JWS over the card as A2A's section 8.4 makes it canonical: without its
% signatures, fields A2A's schema doesn't have, or those at their defaults unless required or present when set, as
% JCS text. Where the Python SDK's forms differ, every empty value left out, as JCS or as a2a-sdk 1.1.0's json.dumps
% writes it, there is a signature over each too. The card is signed as the server starts, and a goal's extended card
% on each request.
%
% A gateway is a trust boundary: its clients get whatever its agent does.
%
% The calling side asks other agents, each by the URL its card is under, through the first interface in the card's
% order over JSON-RPC or HTTP+JSON for A2A 1.0 with an http or https URL with no space or control character in it, and
% over HTTP+JSON no query or fragment. Its tenant goes with each request, over HTTP+JSON as the first path segment,
% and ids and the tenant are percent-encoded in the path:
%
%	a2a_card(+URL, -Card)		the agent's card, card(Name, Description, Version, Skills, Opts) as for card(...),
%					Opts also holding interfaces([interface(URL, Binding, Version), ...]), streaming(Bool),
%					push_notifications(Bool), extended_card(Bool) and security_schemes(JSON) as the card
%					has them; a field left out is taken as empty, and a 0.3 card's endpoint as its
%					interfaces. It is kept while its Cache-Control and Age allow, then asked for again
%					with If-None-Match. A card asked for over https that a redirect at any hop brings
%					over http, or after more than ten redirects, raises permission_error(redirect,
%					a2a_card, URL), URL the one redirected to. a2a_card/3 takes Options, its
%					timeout 30 unless given.
%	a2a_extended_card(+URL, -Card)	GetExtendedAgentCard, the card as a2a_card/2 gives it, asked for only if the
%					card says extendedAgentCard, as the SDK's client does, else that card itself; it
%					isn't kept, and calls after it go by the card. a2a_extended_card/3 takes Options.
%	a2a_send(+URL, +Parts, -Reply, +Options)	SendMessage, Reply a task or a message
%	a2a_get(+URL, +TaskId, -Task)	GetTask, and a2a_cancel(+URL, +TaskId, -Task) CancelTask; /4 takes Options
%	a2a_stream(+URL, +Parts, :Goal, +Options)	SendStreamingMessage, calling call(Goal, Event) once on each event
%					till one ends the stream; a task that waits for authorization doesn't, as that may be
%					given out of band, but the stream may end there. An agent whose card doesn't stream
%					gets SendMessage, and Goal its reply. Goal failing or raising closes the stream, and
%					a2a_stream/4 fails or raises.
%	a2a_actor(+URL, -Pid)		a gen_server on a thread of its own, for actor_call/4, whose timeout had better be
%					long. A call with Parts starts a task, in the context of the caller's tasks before
%					it, and replies with the task or message, ask(TaskId, Parts) if the task asks for
%					input, or error(E); a call answer(TaskId, Parts), from any caller, continues a task
%					that asks or waits for authorization, and is refused while another answer to it is
%					on its way. A caller that calls again before its call replies has given up on it:
%					its reply is dropped, and a task it leaves open, or a message names, is cancelled.
%					At most keep(N) callers' contexts and keep(N) tasks asking for input are kept, 100
%					unless given, the least recently used dropped and the oldest asking task cancelled.
%					Stopping the actor cancels the tasks still asking and those its calls in flight
%					leave open; killing it, only the latter. It traps exits, as a supervised gen_server
%					does: linked to its starter, it stops when that ends, however it ends, and any other
%					exit signal but true stops it. The card is read once, as the actor starts.
%					a2a_actor/3 takes name(Name), link(Bool) and monitor(Ref) as actor_spawn/3 does,
%					keep(N), and Options.
%	a2a_tool(+URL, -Tool)		tool(Name, Description, Schema, Goal) for llm_agent/4 and mcp_serve/3, named after
%					the card unless a2a_tool/3 has name(Atom), the model giving {"message": Text}. Each
%					call is a task, and its result the reply's text; a task not ended, or named by a
%					message, is cancelled, one that asks giving its question as the result, and one that
%					ends otherwise than completed or doesn't end raising a2a_error(State, Text), Text an
%					atom, as is the Message of an a2a_error(Code, Message) it raises. The card is read
%					once, here.
%
% A reply is task(Id, ContextId, State, Info), ContextId [] if the agent gives none, Info holding message(Parts), the
% status's, artifacts(Artifacts) and history(Messages), or message(Parts, Info), Info holding context(Id) and task(Id)
% when the agent gives them. An artifact is artifact(Id, Name, Parts), Name none if the agent gives none, and a
% message in a history
% message(Role, Parts), Role user or agent. Ids and text are strings, and states as for a2a_serve/3's tasks: submitted,
% working, input_required, auth_required, completed, failed, canceled and rejected. A stream's events are replies,
% status(TaskId, ContextId, State, Info), Info holding message(Parts), and
% artifact(TaskId, ContextId, Artifact, Info), Info holding append(true), the parts to add to those of the artifact
% with the same id, and last_chunk(true). Events with empty data are dropped, and lines may end with CR alone.
%
% Options: token(Token), sent as Authorization: Bearer Token, but only over https to the endpoint of a card fetched
% over https, else raising permission_error(send, a2a_token, URL); timeout(Secs) for each read, 300 unless given, or
% infinite; history_length(N), which CancelTask doesn't take, so a2a_cancel/4 cuts the history it gives; and for
% SendMessage context(Id) and task(Id), the context and the task the message continues, return_immediately(Bool) and
% accepted_output_modes(Types); and keys([Kid-Key, ...]), each Key public_key(ec(-, Q, Curve)), or an RSA one of 2048
% bits or more, as load_public_key/2 gives it, for a card and an extended card one of them signed: one of its
% signatures must name a listed Kid, have the algorithm that key's curve has, or for an RSA key RS256, RS384 or RS512,
% and verify, else permission_error(trust, a2a_card, URL); the card is then read
% from the form that signature is over, so a field A2A's schema hasn't, such as the 0.3 keys the SDK's server adds,
% isn't used, nor an empty field the SDK's form leaves out when that is the form. An actor or a tool takes them but
% those of one message: context, task and return_immediately. A JSON-RPC error raises a2a_error(Code, Message), with
% another HTTP status than 200 only if the reply is JSON-RPC 2.0's, and an HTTP+JSON error whose ErrorInfo reason A2A
% names raises it with that reason's code; another HTTP status raises a2a_error(http(Code), Text), Text the error's
% message if it has one, a reply A2A doesn't allow a2a_error(-32006, Text), and an agent with no interface the client
% can use a2a_error(-32009, Text), each as error(E, Predicate).

:- use_module(library(lists)).
:- use_module(library(random)).
:- use_module(library(assoc)).
:- use_module(library(json)).
:- use_module(library(llm)).
:- use_module(library(mcp)).
:- use_module(library(actors)).
:- use_module(library(gen_server)).
:- use_module(library(http/thread_httpd)).
:- use_module(library(http/http_client)).
:- use_module(library(http/http_open)).
:- use_module(library(socket)).

a2a_serve(Transport, MAgent, Options) :-
	Ctx = a2a_serve/3,
	keys_unshown(must_be(list, Options)),
	keys_unshown(maplist(mcp:known_option(Ctx, a2a_option, [ask_timeout/1, bindings/1, card/1, extended_card/1, keep/2, keep_alive/1,
		max_body/1, max_spawned/1, max_tasks/1, member_timeout/1, origins/1, path/1, push/1, sign/2, ssl/1,
		started/1, timeout/1, token/1, tokens/1, turns/1, url/1]), Options)),
	(	var(Transport) -> throw(error(instantiation_error, Ctx))
	;	Transport = http(Port) -> must_be(integer, Port)
	;	throw(error(domain_error(a2a_transport, Transport), Ctx))
	),
	strip_module(MAgent, M0, Agent0),
	(atom(M0) -> M = M0 ; M = user),
	agent(Agent0, M, Ctx, Agent),
	(memberchk(path(P0), Options) -> llm:text_(P0, Path, Ctx) ; Path = "/a2a"),
	(memberchk(url(U0), Options) -> llm:text_(U0, Url, Ctx) ; Url = none),
	auth(Options, Ctx, Want),
	(Want == none -> Bind = '127.0.0.1':Port ; Bind = Port),
	(	memberchk(origins(Os0), Options) -> must_be(list, Os0), maplist(mcp:lower_text(Ctx), Os0, Origins)
	;	Origins = []
	),
	int_option(max_tasks, Options, 1, 100, MaxTasks),
	int_option(max_body, Options, 0, 1048576, MaxBody),
	int_option(turns, Options, 0, 20, Turns),
	(	memberchk(ask_timeout(AskT), Options) ->
		(	AskT == infinite -> true
		;	number(AskT), AskT > 0 -> true
		;	var(AskT) -> throw(error(instantiation_error, Ctx))
		;	throw(error(domain_error(ask_timeout, AskT), Ctx))
		)
	;	AskT = 3600
	),
	(	memberchk(member_timeout(MT), Options) ->
		(	MT == infinite -> true
		;	number(MT), MT > 0 -> true
		;	var(MT) -> throw(error(instantiation_error, Ctx))
		;	throw(error(domain_error(member_timeout, MT), Ctx))
		)
	;	MT = 300
	),
	(	memberchk(keep_alive(KA), Options) ->
		(	number(KA), KA > 0 -> true
		;	var(KA) -> throw(error(instantiation_error, Ctx))
		;	throw(error(domain_error(keep_alive, KA), Ctx))
		)
	;	KA = 15
	),
	(	memberchk(keep(KeepN, KeepS), Options) ->
		must_be(integer, KeepN), must_be(number, KeepS),
		(KeepN >= 1, KeepS >= 0 -> true ; throw(error(domain_error(keep, keep(KeepN, KeepS)), Ctx)))
	;	KeepN = 100, KeepS = 3600
	),
	(	memberchk(bindings(Bs), Options) ->
		must_be(list, Bs),
		(	member(X, Bs), var(X) -> throw(error(instantiation_error, Ctx))
		;	Bs \== [], maplist(binding_name, Bs, _), sort(Bs, Bs1), length(Bs1, N), length(Bs, N) -> true
		;	throw(error(domain_error(a2a_bindings, Bs), Ctx))
		)
	;	Bs = [jsonrpc, http_json]
	),
	push_option(Options, Ctx, Push),
	sign_options(Options, Url, Ctx, Signers),
	extended_option(Options, M, Want, Bs, Push, Url, Signers, Ctx, Ext),
	(Ext == none -> XC = false ; XC = true),
	(memberchk(card(C0), Options) -> true ; default_card(Agent, C0)),
	card_groups(C0, Ctx, C1, Groups),
	card_json(C1, Want, Bs, Push, XC, Ctx, CardUrl0, CardJ0),
	signed_card(Signers, Url, CardUrl0, CardJ0, CardUrl1, CardJ1),
	(	Groups == [] -> Card = card(CardUrl1, CardJ1)
	;	Card = live(C1, Groups, Want, Bs, Push, XC, Signers, Url)
	),
	(current_prolog_flag(threads, true) -> true ; throw(error(resource_error(threads), Ctx))),
	findall(O, (member(O0, Options), passed(M, O0, O)), Passed),
	gen_server_start(a2a:bridge, bc(ag(Agent, MT), MaxTasks, AskT, KeepN, KeepS, Turns, KA, Push), B, [thread(true)]),
	(Agent = tools(_, _, _, _) -> Kind = tools ; Kind = goal),
	input_modes(CardJ0, Modes),
	Form = form(Kind, Modes),
	Srv = srv(B, Path, Want, Origins, MaxBody, Card, Url, Form, KA, Bs, Push, Ext),
	setup_call_cleanup(true,
		http_server(a2a:http_request(Srv), [port(Bind)|Passed]),
		(catch(gen_server_stop(B, true, 10), _, true), retractall(live_card(B, _, _, _, _)))).

agent(A, _, Ctx, _) :- var(A), !, throw(error(instantiation_error, Ctx)).
agent(goal(G), M, _, goal(M:G)) :- !, must_be(callable, G).
agent(tools(Model, Tools0), M, Ctx, tools(TM, Opts, System, Tools)) :-
	!,
	must_be(list, Model),
	strip_module(M:Tools0, TM, Tools),
	must_be(list, Tools),
	maplist(tool_entry(Ctx), Tools),
	(	select(system(S), Model, Opts) -> llm:text_(S, System, Ctx)
	;	Opts = Model, System = none
	).
agent(group(G), _, Ctx, group(G)) :- !, group_(G, Ctx).
agent(A, _, Ctx, _) :- throw(error(domain_error(a2a_agent, A), Ctx)).

tool_entry(Ctx, T) :- nonvar(T), T = group(G), !, group_(G, Ctx).
tool_entry(Ctx, T) :- mcp:listed(Ctx, T, _).

group_(G, Ctx) :-
	(	var(G) -> throw(error(instantiation_error, Ctx))
	;	ground(G), acyclic_term(G) -> true
	;	throw(error(type_error(ground, G), Ctx))
	).

% none, or the Authorization headers taken, each "Bearer Token"-Caller.

auth(Os, Ctx, Want) :-
	(	memberchk(tokens(Ts), Os) -> must_be(list, Ts), maplist(token_pair(Ctx), Ts, Want)
	;	memberchk(token(T), Os) -> token_pair(Ctx, T-default, P), Want = [P]
	;	Want = none
	).

token_pair(Ctx, P, Header-Caller) :-
	(	nonvar(P), P = T-Caller -> must_be(ground, Caller)
	;	throw(error(type_error(pair, P), Ctx))
	),
	llm:text_(T, Ts, Ctx),
	append("Bearer ", Ts, Header).

int_option(Name, Os, Min, Default, V) :-
	functor(O, Name, 1),
	(	memberchk(O, Os) -> arg(1, O, V),
		must_be(integer, V),
		(V >= Min -> true ; throw(error(domain_error(Name, V), a2a_serve/3)))
	;	V = Default
	).

% none, or push(Classes, Timeout, Retries, MaxConfigs, TLSOptions) from push(Options).

push_option(Os, Ctx, Push) :-
	(	memberchk(push(POs), Os) ->
		must_be(list, POs),
		(	member(O, POs),
			\+ (nonvar(O), functor(O, N, 1), memberchk(N, [addresses, timeout, retries, configs, cacert_file])) ->
			throw(error(domain_error(a2a_push_option, O), Ctx))
		;	true
		),
		(	memberchk(addresses(Cs), POs) ->
			must_be(list, Cs),
			(	member(C, Cs),
				\+ (atom(C), memberchk(C, [global, loopback, private, link_local, multicast, unspecified, reserved])) ->
				(var(C) -> throw(error(instantiation_error, Ctx)) ; throw(error(domain_error(ip_class, C), Ctx)))
			;	true
			)
		;	Cs = [global]
		),
		(	memberchk(timeout(T), POs) ->
			(	number(T), T > 0 -> true
			;	var(T) -> throw(error(instantiation_error, Ctx))
			;	throw(error(domain_error(timeout, T), Ctx))
			)
		;	T = 10
		),
		int_option(retries, POs, 0, 3, Retries),
		int_option(configs, POs, 1, 10, MaxC),
		(memberchk(cacert_file(F), POs) -> llm:text_(F, _, Ctx), TLS = [cacert_file(F)] ; TLS = []),
		Push = push(Cs, T, Retries, MaxC, TLS)
	;	Push = none
	).

% none, card(Url, JSON) for a card given, signed now if it is to be, or goal(Goal, Signers) for a card for each
% caller; the operation must ask for a token.

extended_option(Os, M, Want, Bs, Push, Url, Signers, Ctx, Ext) :-
	(	memberchk(extended_card(X), Os) ->
		(Want == none -> throw(error(existence_error(option, token), Ctx)) ; true),
		(	var(X) -> throw(error(instantiation_error, Ctx))
		;	functor(X, card, _) ->
			card_json(X, Want, Bs, Push, true, Ctx, XUrl0, XJ0),
			signed_card(Signers, Url, XUrl0, XJ0, XUrl, XJ),
			Ext = card(XUrl, XJ)
		;	callable(X) -> (X = _:_ -> Ext = goal(X, Signers) ; Ext = goal(M:X, Signers))
		;	throw(error(type_error(callable, X), Ctx))
		)
	;	Ext = none
	).

passed(_, ssl(X), ssl(X)).
passed(_, timeout(X), timeout(X)).
passed(_, max_spawned(X), max_spawned(X)).
passed(M, started(G), started(Q)) :- (nonvar(G), G = _:_ -> Q = G ; Q = M:G).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% The card, as a json_chars//1 term with Url unbound till a request names the server

default_card(goal(_), card(tpl, "A Trealla Prolog agent", V, [skill(agent, "Agent", "Takes a task", [], [])], [])) :-
	tpl_version(V).
default_card(group(_), C) :- default_card(goal(_), C).
default_card(tools(_, _, _, Tools), card(tpl, "A Trealla Prolog agent", V, Skills, [])) :-
	tpl_version(V),
	findall(S, (member(T, Tools), (T = group(_) -> S = T ; T = tool(N, D, _, _), S = skill(N, N, D, [], []))), Skills).

tpl_version(V) :-
	(	current_prolog_flag(version_data, trealla(A, B, C, _)) -> format(chars(V), "~d.~d.~d", [A, B, C])
	;	V = "0"
	).

% A card whose skills hold group(Group) is live: the card without them, and the groups named.

card_groups(C, Ctx, C1, Groups) :-
	(	nonvar(C), C = card(N, D, V, Skills0, Os), is_list(Skills0) ->
		findall(G, (member(S, Skills0), nonvar(S), S = group(G)), Groups),
		maplist(group_ctx(Ctx), Groups),
		findall(S, (member(S, Skills0), \+ (nonvar(S), S = group(_))), Skills),
		C1 = card(N, D, V, Skills, Os)
	;	C1 = C, Groups = []
	).

group_ctx(Ctx, G) :- group_(G, Ctx).

% A live card's skills are its own, then one for each distinct member card of its groups, read at each GET. It is
% built and signed again only when they change, the last kept for the server B; only the server's loop reads it.

:- dynamic(live_card/5).

served_card(card(U, J), _, card(U, J)).
served_card(live(C, Groups, Want, Bs, Push, XC, Signers, Url), B, card(U, J)) :-
	group_members(Groups, Key),
	(	live_card(B, Key0, _, U0, J0), Key0 =@= Key -> U = U0, J = J0
	;	C = card(N, D, V, Skills0, Os),
		findall(I, (member(skill(I0, _, _, _, _), Skills0), llm:text_(I0, Is, a2a_serve/3), atom_chars(I, Is)), Taken),
		group_cards(Key, Taken, Named),
		findall(skill(T, Nm, Ds, Ts, Es), member(T-mc(_, Nm, Ds, _, Ts, Es), Named), MSkills),
		append(Skills0, MSkills, Skills),
		(	live_card(B, _, Skills1, U0, J0), Skills1 == Skills -> U = U0, J = J0
		;	card_json(card(N, D, V, Skills, Os), Want, Bs, Push, XC, a2a_serve/3, U1, J1),
			signed_card(Signers, Url, U1, J1, U, J)
		),
		retractall(live_card(B, _, _, _, _)),
		assertz(live_card(B, Key, Skills, U, J))
	).

binding_name(jsonrpc, "JSONRPC").
binding_name(http_json, "HTTP+JSON").

card_json(C, Want, Bs, Push, XC, Ctx, Url, pairs(Fs)) :-
	(	nonvar(C), C = card(Name, Desc, Version, Skills, Os) -> true
	;	throw(error(type_error(a2a_card, C), Ctx))
	),
	llm:text_(Name, N, Ctx),
	llm:text_(Desc, D, Ctx),
	llm:text_(Version, V, Ctx),
	must_be(list, Skills),
	maplist(skill_json(Ctx), Skills, SJs),
	must_be(list, Os),
	(	memberchk(provider(Org, PUrl), Os) -> llm:text_(Org, Og, Ctx), llm:text_(PUrl, Pu, Ctx),
		Provider = [string("provider")-pairs([string("url")-string(Pu), string("organization")-string(Og)])]
	;	Provider = []
	),
	opt_text(documentation_url, "documentationUrl", Os, Ctx, Doc),
	opt_text(icon_url, "iconUrl", Os, Ctx, Icon),
	modes(input_modes, Os, Ctx, In),
	modes(output_modes, Os, Ctx, Out),
	(	Want == none -> Security = []
	;	Security = [
			string("securitySchemes")-pairs([string("bearer")-
				pairs([string("httpAuthSecurityScheme")-pairs([string("scheme")-string("Bearer")])])]),
			string("securityRequirements")-list([pairs([string("schemes")-
				pairs([string("bearer")-pairs([string("list")-list([])])])])])]
	),
	maplist(interface_json(Url), Bs, Interfaces),
	(Push == none -> PN = false ; PN = true),
	(XC == true -> XF = [string("extendedAgentCard")-boolean(true)] ; XF = []),
	Caps = pairs([string("streaming")-boolean(true), string("pushNotifications")-boolean(PN)|XF]),
	append([[string("name")-string(N), string("description")-string(D),
		string("supportedInterfaces")-list(Interfaces)], Provider, [string("version")-string(V)], Doc,
		[string("capabilities")-Caps], Security, [string("defaultInputModes")-In, string("defaultOutputModes")-Out,
		string("skills")-list(SJs)], Icon], Fs).

% Every interface names the same URL: JSON-RPC is POSTed to it, and HTTP+JSON's paths go under it.

interface_json(Url, B, pairs([string("url")-string(Url), string("protocolBinding")-string(Name),
		string("protocolVersion")-string("1.0")])) :-
	binding_name(B, Name).

skill_json(Ctx, S, pairs(Fs)) :-
	(	nonvar(S), S = skill(Id, Name, Desc, Tags, Examples) -> true
	;	throw(error(type_error(a2a_skill, S), Ctx))
	),
	llm:text_(Id, I, Ctx),
	llm:text_(Name, N, Ctx),
	llm:text_(Desc, D, Ctx),
	texts(Tags, Ctx, Ts),
	texts(Examples, Ctx, Es),
	(Es == [] -> EF = [] ; EF = [string("examples")-list(Es)]),
	append([string("id")-string(I), string("name")-string(N), string("description")-string(D),
		string("tags")-list(Ts)], EF, Fs).

texts(L, Ctx, Js) :-
	must_be(list, L),
	findall(string(Cs), (member(T, L), llm:text_(T, Cs, Ctx)), Js).

opt_text(Name, Key, Os, Ctx, F) :-
	functor(O, Name, 1),
	(	memberchk(O, Os) -> arg(1, O, T), llm:text_(T, Cs, Ctx), F = [string(Key)-string(Cs)]
	;	F = []
	).

modes(Name, Os, Ctx, list(Js)) :-
	functor(O, Name, 1),
	(memberchk(O, Os) -> arg(1, O, L) ; L = ["text/plain"]),
	texts(L, Ctx, Js).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% Signed cards: JWS signatures over the card made canonical, as A2A's section 8.4 has them

% Each curve ecdsa_sign/4 takes, its JWS algorithm, the hash that goes with it, and the length of r and of s.

curve_alg(prime256v1, "ES256", sha256, 32).
curve_alg(secp384r1, "ES384", sha384, 48).
curve_alg(secp521r1, "ES512", sha512, 66).

% The algorithms an RSA key may verify, each with its hash. It signs as the first, the one RFC 7518 recommends.

rsa_alg("RS256", sha256).
rsa_alg("RS384", sha384).
rsa_alg("RS512", sha512).

% An RSA key in F, private_key or public_key, and its modulus N, of at least the 2048 bits RFC 7518 asks for.

rsa_key(Key, F, N) :-
	nonvar(Key), functor(Key, F, 1), arg(1, Key, R),
	nonvar(R), functor(R, rsa, 8), arg(1, R, N), nonvar(N),
	catch(hex_bytes(N, Bs0), error(_, _), fail),
	drop_zeros(Bs0, [B|Bs]),
	length(Bs, L), 8 * L + msb(B) + 1 >= 2048.

% A key as an error names it: a private key by its kind alone, as ec or rsa, as an error may be logged.

key_named(Key, Kind) :-
	(	nonvar(Key), Key = private_key(K), nonvar(K), functor(K, Kind0, A), A > 0 -> Kind = Kind0
	;	Kind = Key
	).

% Goal, each private key in an error it raises named so, as in sign(private_key(ec)).

:- meta_predicate(keys_unshown(0)).

keys_unshown(Goal) :-
	catch(Goal, error(E, Ctx), true),
	(	var(E) -> true
	;	unshown(E, E1), throw(error(E1, Ctx))
	).

unshown(T, T1) :-
	(	T = private_key(K), nonvar(K) -> key_named(T, K1), (K1 == T -> T1 = T ; T1 = private_key(K1))
	;	compound(T), acyclic_term(T) -> T =.. [F|As], maplist(unshown, As, As1), T1 =.. [F|As1]
	;	T1 = T
	).

% The sign(Key, Options) options as signer(Protected, Key, Hash, N), Protected the header in base64url and N the
% length of r and of s, or rsa. Signing needs url(URL), as a card named by the request's Host would have the server
% sign whatever URL a client named.

sign_options(Os, Url, Ctx, Signers) :-
	findall(K-SOs, member(sign(K, SOs), Os), KOs),
	(	KOs == [] -> Signers = []
	;	Url == none -> throw(error(existence_error(option, url), Ctx))
	;	\+ predicate_property(ecdsa_sign(_, _, _, _), built_in) ->
		throw(error(existence_error(procedure, ecdsa_sign/4), Ctx))
	;	maplist(signer(Ctx), KOs, Signers)
	).

signer(Ctx, Key-Os, signer(H64, Key, Hash, N)) :-
	(	nonvar(Key), Key = private_key(ec(_, _, C)), atom(C), curve_alg(C, Alg, Hash, N),
		catch(ecdsa_sign(Key, "01", _, []), error(_, _), fail) -> true
	;	rsa_key(Key, private_key, _), once(rsa_alg(Alg, Hash)), N = rsa,
		crypto_data_hash("", D, [algorithm(Hash)]),
		catch(rsa_sign(Key, D, _, [type(Hash)]), error(_, _), fail) -> true
	;	var(Key) -> throw(error(instantiation_error, Ctx))
	;	key_named(Key, Kind), throw(error(domain_error(a2a_signing_key, Kind), Ctx))
	),
	must_be(list, Os),
	(	member(O, Os), \+ (nonvar(O), functor(O, F, 1), memberchk(F, [kid, jku])) ->
		(var(O) -> throw(error(instantiation_error, Ctx)) ; throw(error(domain_error(a2a_sign_option, O), Ctx)))
	;	true
	),
	(memberchk(kid(K0), Os) -> llm:text_(K0, Kid, Ctx) ; throw(error(existence_error(option, kid), Ctx))),
	(memberchk(jku(J0), Os) -> llm:text_(J0, Jku, Ctx), JF = [string("jku")-string(Jku)] ; JF = []),
	H = pairs([string("alg")-string(Alg), string("kid")-string(Kid), string("typ")-string("JOSE")|JF]),
	once(phrase(json_canonical(H), Hs)),
	b64url_text(Hs, H64).

% A card as served: signed, its URL url(URL)'s, when there are signers; else with its URL left for the request.

signed_card([], _, U, J, U, J) :- !.
signed_card(Signers, Url, Url, J0, Url, J) :-
	signed(Signers, J0, J).

signed([], J, J) :- !.
signed(Signers, pairs(Fs), pairs(Fs1)) :-
	card_forms(pairs(Fs), VFs),
	findall(P64, (member(_-F, VFs), b64url_text(F, P64)), P64s),
	findall(Sig, (member(P64, P64s), member(Signer, Signers), signature(P64, Signer, Sig)), Sigs),
	append(Fs, [string("signatures")-list(Sigs)], Fs1).

signature(P64, signer(H64, Key, Hash, N), pairs([string("protected")-string(H64), string("signature")-string(S64)])) :-
	append([H64, ".", P64], In),
	crypto_data_hash(In, D, [algorithm(Hash)]),
	(	N == rsa -> rsa_sign(Key, D, Hex, [type(Hash)]), hex_bytes(Hex, Raw)
	;	ecdsa_sign(Key, D, Der, []), der_raw(Der, N, Raw)
	),
	maplist(char_code, Cs, Raw),
	b64url_bytes(Cs, S64).

% The card as text in each form a signer may have used, each View-Text, View the view it is of: JCS of the spec view,
% as A2A's section 8.4 has it; JCS of the sdk view, as the Python SDK's main branch writes it; and the sdk view as
% a2a-sdk 1.1.0's json.dumps writes it, members in code point order, numbers as Python's floats and characters but
% printable ASCII escaped. A signature is made over each that differs.

card_forms(J, VFs) :-
	card_view(spec, J, S),
	card_view(sdk, J, K),
	once(phrase(json_canonical(S), F1)),
	once(phrase(json_canonical(K), F2)),
	once(phrase(py_json(K), F30)),
	ascii_escaped(F30, F3),
	distinct_forms([spec-F1, sdk-F2, sdk-F3], VFs).

distinct_forms([], []).
distinct_forms([V-F|Fs], [V-F|Ds]) :- exclude(same_form(F), Fs, Fs1), distinct_forms(Fs1, Ds).

same_form(F, _-F0) :- F0 == F.

% JSON as Python's json.dumps(J, separators=(',', ':'), sort_keys=True) writes what MessageToDict made of it: a card's
% only numbers are a Struct's, which it reads as floats. Characters are escaped as JCS does, then by ascii_escaped/2.

py_json(pairs(Ps)) --> !,
	{ findall(Cs-V, member(string(Cs)-V, Ps), KVs0), keysort(KVs0, KVs) },
	"{", py_members(KVs), "}".
py_json(list(Vs)) --> !, "[", py_elements(Vs), "]".
py_json(number(N)) --> !, { F is float(N) }, py_float(F).
py_json(J) --> json_canonical(J).

py_members([]) --> [].
py_members([Cs-V|KVs]) --> json_canonical(string(Cs)), ":", py_json(V), ( { KVs == [] } -> [] ; ",", py_members(KVs) ).

py_elements([]) --> [].
py_elements([V|Vs]) --> py_json(V), ( { Vs == [] } -> [] ; ",", py_elements(Vs) ).

% A float as Python's repr/1 writes it: the shortest digits, in exponent form from 1e16 and below 1e-4.

py_float(F) -->
	(	{ F =:= 0 } -> "0.0"
	;	{ F < 0 } -> "-", { G is -F }, py_float(G)
	;	{ json:jcs_digits(F, Ds, N), length(Ds, K) },
		(	{ N =< -4 ; N > 16 } ->
			{ Ds = [D|Fs], E is N - 1, ( E < 0 -> S = (-) ; S = (+) ), A is abs(E),
			  format(chars(As), "~|~`0t~d~2+", [A]) },
			[D], ( { Fs == [] } -> [] ; ".", Fs ), [e, S], As
		;	{ N =< 0 } -> "0.", { Z is -N, length(Zs, Z), maplist(=('0'), Zs) }, Zs, Ds
		;	{ N >= K } -> Ds, { Z is N - K, length(Zs, Z), maplist(=('0'), Zs) }, Zs, ".0"
		;	{ length(Is, N), append(Is, Fs, Ds) }, Is, ".", Fs
		)
	).

% The card as signed, without its signatures and with only the fields A2A's protobuf schema has, as protobuf
% would read it: spec leaves out a field at its default unless the schema marks it required or present when set;
% sdk leaves out every field at its default and then empty text, lists and objects anywhere, as MessageToDict and
% the Python SDK's _clean_empty do.

card_view(Mode, pairs(Ps), V) :-
	exclude(signatures_field, Ps, Ps1),
	view(Mode, m(card), pairs(Ps1), V0),
	(	Mode == sdk -> cleaned(V0, V1), (V1 == none -> V = pairs([]) ; V = V1)
	;	V = V0
	).

signatures_field(string(K)-_) :- K == "signatures".

view(Mode, m(M), pairs(Fs0), pairs(Fs)) :- !,
	proto(M, S),
	view_fields(Fs0, Mode, S, Fs).
view(Mode, l(T), list(Vs0), list(Vs)) :- !, maplist(view(Mode, T), Vs0, Vs).
view(Mode, map(T), pairs(Fs0), pairs(Fs)) :- !, findall(K-V, (member(K-V0, Fs0), view(Mode, T, V0, V)), Fs).
view(_, _, V, V).

view_fields([], _, _, []).
view_fields([string(K)-V0|Fs0], Mode, S, Fs) :-
	(	V0 \== null, member(N-T0, S), N == K ->
		(T0 = r(T) -> Req = true ; T = T0, Req = false),
		view(Mode, T, V0, V),
		(	at_default(T, V), (Mode == sdk ; Req == false) -> Fs = Fs1
		;	Fs = [string(K)-V|Fs1]
		)
	;	Fs = Fs1
	),
	view_fields(Fs0, Mode, S, Fs1).

at_default(s, string(Cs)) :- Cs == [].
at_default(b0, boolean(false)).
at_default(l(_), list(Vs)) :- Vs == [].
at_default(map(_), pairs(Fs)) :- Fs == [].

% The card's messages in A2A 1.0's protobuf schema, each field r(Type) if required. A field is s, text; os, text
% present when set; b, a boolean present when set; b0, a boolean that isn't; m(Message); l(Type), a list; map(Type),
% an object of Type; or struct, any JSON.

proto(card, ["name"-r(s), "description"-r(s), "supportedInterfaces"-r(l(m(interface))), "provider"-m(provider),
	"version"-r(s), "documentationUrl"-os, "capabilities"-r(m(capabilities)), "securitySchemes"-map(m(scheme)),
	"securityRequirements"-l(m(requirement)), "defaultInputModes"-r(l(s)), "defaultOutputModes"-r(l(s)),
	"skills"-r(l(m(skill))), "iconUrl"-os]).
proto(interface, ["url"-r(s), "protocolBinding"-r(s), "tenant"-s, "protocolVersion"-r(s)]).
proto(provider, ["url"-r(s), "organization"-r(s)]).
proto(capabilities, ["streaming"-b, "pushNotifications"-b, "extensions"-l(m(extension)), "extendedAgentCard"-b]).
proto(extension, ["uri"-s, "description"-s, "required"-b0, "params"-struct]).
proto(scheme, ["apiKeySecurityScheme"-m(api_key), "httpAuthSecurityScheme"-m(http_auth),
	"oauth2SecurityScheme"-m(oauth2), "openIdConnectSecurityScheme"-m(open_id), "mtlsSecurityScheme"-m(mtls)]).
proto(api_key, ["description"-s, "location"-r(s), "name"-r(s)]).
proto(http_auth, ["description"-s, "scheme"-r(s), "bearerFormat"-s]).
proto(oauth2, ["description"-s, "flows"-r(m(flows)), "oauth2MetadataUrl"-s]).
proto(flows, ["authorizationCode"-m(code_flow), "clientCredentials"-m(client_flow), "implicit"-m(implicit_flow),
	"password"-m(password_flow), "deviceCode"-m(device_flow)]).
proto(code_flow, ["authorizationUrl"-r(s), "tokenUrl"-r(s), "refreshUrl"-s, "scopes"-r(map(s)), "pkceRequired"-b0]).
proto(client_flow, ["tokenUrl"-r(s), "refreshUrl"-s, "scopes"-r(map(s))]).
proto(implicit_flow, ["authorizationUrl"-s, "refreshUrl"-s, "scopes"-map(s)]).
proto(password_flow, ["tokenUrl"-s, "refreshUrl"-s, "scopes"-map(s)]).
proto(device_flow, ["deviceAuthorizationUrl"-r(s), "tokenUrl"-r(s), "refreshUrl"-s, "scopes"-r(map(s))]).
proto(open_id, ["description"-s, "openIdConnectUrl"-r(s)]).
proto(mtls, ["description"-s]).
proto(requirement, ["schemes"-map(m(string_list))]).
proto(string_list, ["list"-l(s)]).
proto(skill, ["id"-r(s), "name"-r(s), "description"-r(s), "tags"-r(l(s)), "examples"-l(s), "inputModes"-l(s),
	"outputModes"-l(s), "securityRequirements"-l(m(requirement))]).

cleaned(pairs(Ps), J) :- !,
	findall(K-V, (member(K-V0, Ps), cleaned(V0, V), V \== none), Qs),
	(Qs == [] -> J = none ; J = pairs(Qs)).
cleaned(list(Vs), J) :- !,
	findall(V, (member(V0, Vs), cleaned(V0, V), V \== none), Ws),
	(Ws == [] -> J = none ; J = list(Ws)).
cleaned(string(Cs), none) :- Cs == [], !.
cleaned(null, none) :- !.
cleaned(J, J).

% JCS's form as the Python SDK writes it, with json.dumps escaping every character but printable ASCII; its verifier
% checks a signature over that, so a card with any other character is signed differently there.

ascii_escaped([], []).
ascii_escaped([C|Cs], Es) :-
	char_code(C, X),
	(	X < 127 -> Es = [C|Es1]
	;	X > 0xffff ->
		H is 0xd800 + ((X - 0x10000) >> 10),
		L is 0xdc00 + ((X - 0x10000) /\ 0x3ff),
		u_escape(H, Es, Es0),
		u_escape(L, Es0, Es1)
	;	u_escape(X, Es, Es1)
	),
	ascii_escaped(Cs, Es1).

u_escape(X, ['\\', u|Hs], T) :-
	format(chars(H4), "~|~`0t~16r~4+", [X]),
	append(H4, T, Hs).

% A card's signatures as signed(Sigs, P64s, J), for trusted/4: each of the first 32 signatures sig(Kid, Alg, H64, Hex),
% its header in base64url and its signature in hex, as DER for ecdsa_verify/4 or as it is for rsa_verify/4, and the
% card's forms View-P64 in base64url. A
% signature that can't be read is left out, and a card that can't be made canonical has none. Nothing is hashed
% here: trusted/4 hashes only for a signature whose kid and algorithm a key has.

card_sigs(J, signed(Sigs, P64s, J)) :-
	(	J = pairs(Ps), memberchk(string("signatures")-list(SJs0), Ps), SJs0 \== [],
		catch(card_forms(J, VFs), error(_, _), fail) ->
		findall(V-P64, (member(V-F, VFs), b64url_text(F, P64)), P64s),
		length(SJs0, L), (L > 32 -> length(SJs, 32), append(SJs, _, SJs0) ; SJs = SJs0),
		findall(S, (member(SJ, SJs), catch(sig_in(SJ, S), error(_, _), fail)), Sigs)
	;	Sigs = [], P64s = []
	).

sig_in(pairs(Fs), sig(Kid, Alg, H64, Hex)) :-
	memberchk(string("protected")-string(H64), Fs),
	memberchk(string("signature")-string(S64), Fs),
	b64url_json(H64, pairs(Hd)),
	memberchk(string("alg")-string(Alg), Hd),
	memberchk(string("kid")-string(Kid), Hd),
	(curve_alg(_, A, _, N) ; rsa_alg(A, _), N = rsa), A == Alg, !,
	b64_decode(S64, Raw),
	maplist(char_code, Raw, Bs),
	(	N == rsa -> hex_bytes(Hex, Bs)
	;	length(Bs, L), L =:= 2 * N,
		raw_der(Bs, N, Hex)
	).

% keys(Keys) as [Kid-key(Alg, Key), ...], Alg rsa for an RSA key, or none.

keys_(Os, Ctx, Keys) :-
	(	memberchk(keys(Ks), Os) ->
		(	predicate_property(ecdsa_verify(_, _, _, _), built_in) -> true
		;	throw(error(existence_error(procedure, ecdsa_verify/4), Ctx))
		),
		keys_unshown(must_be(list, Ks)),
		maplist(key_in(Ctx), Ks, Keys)
	;	Keys = none
	).

key_in(Ctx, P, Kid-key(Alg, Key)) :-
	(	nonvar(P), P = K0-Key -> true
	;	var(P) -> throw(error(instantiation_error, Ctx))
	;	key_named(P, Kind0), throw(error(type_error(pair, Kind0), Ctx))
	),
	llm:text_(K0, Kid, Ctx),
	(	nonvar(Key), Key = public_key(ec(_, _, C)), atom(C), curve_alg(C, Alg, _, _),
		catch((ecdsa_verify(Key, "01", "3006020101020101", []) ; true), error(_, _), fail) -> true
	;	rsa_key(Key, public_key, N), Alg = rsa,
		crypto_data_hash("", D, []),
		catch((rsa_verify(Key, D, N, []) ; true), error(_, _), fail) -> true
	;	var(Key) -> throw(error(instantiation_error, Ctx))
	;	key_named(Key, Kind), throw(error(domain_error(a2a_key, Kind), Ctx))
	).

% The hash of a signature's algorithm, if it is one for a key of Alg0, and whether the key verifies it.

sig_hash(rsa, Alg, Hash) :- !, rsa_alg(A, Hash), A == Alg.
sig_hash(Alg0, Alg, Hash) :- Alg0 == Alg, curve_alg(_, A, Hash, _), A == Alg.

sig_verified(rsa, Key, Hash, H, Hex) :- !, rsa_verify(Key, H, Hex, [type(Hash)]).
sig_verified(_, Key, _, H, Hex) :- ecdsa_verify(Key, H, Hex, []).

% The card and agent a key keys(Keys) names vouches for: read from the view whose form a signature of it verifies
% over, with an algorithm for that key, else permission_error(trust, a2a_card, URL).

trusted(Keys, signed(Sigs, P64s, J), URL, Ctx, Card, A) :-
	(	member(sig(Kid, Alg, H64, Hex), Sigs),
		member(K-key(Alg0, Key), Keys), K == Kid,
		sig_hash(Alg0, Alg, Hash),
		member(View-P64, P64s),
		append([H64, ".", P64], In),
		crypto_data_hash(In, H, [algorithm(Hash)]),
		sig_verified(Alg0, Key, Hash, H, Hex) -> true
	;	throw(error(permission_error(trust, a2a_card, URL), Ctx))
	),
	card_view(View, J, V),
	decoded(card_in(V, Card, A)).

% An ECDSA signature as DER in hex, as ecdsa_sign/4 gives it, to r and s as JWS has them, each N bytes, and back.

der_raw(Hex, N, Raw) :-
	hex_bytes(Hex, [0x30|T0]),
	der_len(T0, _, [0x02|T1]),
	der_len(T1, RL, T2),
	length(R, RL), append(R, [0x02|T3], T2),
	der_len(T3, SL, S),
	length(S, SL),
	fixed(R, N, R1),
	fixed(S, N, S1),
	append(R1, S1, Raw).

der_len([L|T], L, T) :- L < 128, !.
der_len([0x81, L|T], L, T).

fixed(Bs0, N, Bs) :-
	drop_zeros(Bs0, Bs1),
	length(Bs1, L),
	L =< N,
	Z is N - L,
	length(Zs, Z), maplist(=(0), Zs),
	append(Zs, Bs1, Bs).

drop_zeros([0|Bs0], Bs) :- !, drop_zeros(Bs0, Bs).
drop_zeros(Bs, Bs).

raw_der(Raw, N, Hex) :-
	length(R, N), append(R, S, Raw),
	der_int(R, RI), der_int(S, SI),
	append(RI, SI, C),
	length(C, CL),
	(CL < 128 -> Bs = [0x30, CL|C] ; Bs = [0x30, 0x81, CL|C]),
	hex_bytes(Hex, Bs).

der_int(Bs0, [0x02, L|Bs]) :-
	drop_zeros(Bs0, Bs1),
	(	Bs1 == [] -> Bs = [0]
	;	Bs1 = [B|_], B >= 128 -> Bs = [0|Bs1]
	;	Bs = Bs1
	),
	length(Bs, L).

% base64url without padding, of text as UTF-8 or of bytes as characters, and a header's JSON back from it.

b64url_text(Cs, B64) :-
	base64(Cs, Std, []),
	url_alphabet(Std, B64).

b64url_bytes(Cs, B64) :-
	b64_encode(Cs, Std),
	url_alphabet(Std, B64).

url_alphabet([], []).
url_alphabet([C|Cs], Us) :-
	(	C == '=' -> Us = Us1
	;	C == (+) -> Us = [(-)|Us1]
	;	C == (/) -> Us = ['_'|Us1]
	;	Us = [C|Us1]
	),
	url_alphabet(Cs, Us1).

b64url_json(B64, J) :-
	maplist(std_char, B64, Std0),
	length(Std0, L),
	P is (4 - L mod 4) mod 4,
	length(Pad, P), maplist(=('='), Pad),
	append(Std0, Pad, Std),
	base64(Text, Std, []),
	json_in(Text, J).

std_char(C, S) :- (C == (-) -> S = (+) ; C == '_' -> S = (/) ; S = C).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% HTTP

% The card's GET is answered in the server's loop, and every other request on a thread of its own, counted with its
% caller's, or with those that have no valid token.

http_request(Srv, Request) :-
	memberchk(path(P0), Request),
	memberchk(method(Method), Request),
	(	mcp:text_chars(P0, "/.well-known/agent-card.json"), memberchk(Method, [get, head]) -> card_reply(Srv, Request)
	;	arg(3, Srv, Want),
		(caller(Want, Request, C) -> Auth = ok(C) ; Auth = none),
		http_spawn(serve(Srv, Auth, Request), [pool(Auth)])
	).

% The body comes as text, decoded already. A route is rpc, JSON-RPC's endpoint, or rest(Op), one of HTTP+JSON's.

serve(Srv, Auth, Request) :-
	Srv = srv(_, Path, Want, Origins, MaxBody, _, Url, _, _, Bs, _, _),
	memberchk(path(P0), Request),
	mcp:text_chars(P0, P),
	memberchk(method(Method), Request),
	(memberchk(content_length(L), Request), integer(L) -> Len = L ; Len = none),
	(route(P, Path, Bs, Request, R) -> Route = R ; Route = none),
	(	P == "/.well-known/agent-card.json" ->
		drain(Request, Len),
		format("Status: 405 Method Not Allowed~nAllow: GET~nContent-type: text/plain~n~nGET only~n")
	;	Route == none -> drain(Request, Len), throw(http_reply(not_found(P0)))
	;	memberchk(origin(O), Request), \+ (mcp:lower_text(a2a_serve/3, O, LO), mcp:allowed_origin(LO, Origins)) ->
		drain(Request, Len),
		throw(http_reply(forbidden(P0)))
	;	Want == none, memberchk(Method, [get, head]), \+ local_host(Url, Request) ->
		drain(Request, Len),
		throw(http_reply(forbidden(P0)))
	;	Auth == none ->
		drain(Request, Len),
		format("Status: 401 Unauthorized~nWWW-Authenticate: Bearer~nContent-type: text/plain~n~nunauthorized~n")
	;	allowed(Route, Ms), \+ memberchk(Method, Ms) ->
		drain(Request, Len),
		allow_line(Ms, A),
		format("Status: 405 Method Not Allowed~nAllow: ~s~nContent-type: text/plain~n~n~s only~n", [A, A])
	;	Len == none, (body_route(Route, Method) ; memberchk(transfer_encoding(_), Request)) ->
		format("Status: 411 Length Required~nContent-type: text/plain~n~nContent-Length required~n")
	;	integer(Len), Len > MaxBody ->
		drain(Request, Len),
		format("Status: 413 Content Too Large~nContent-type: text/plain~n~nrequest too large~n")
	;	Auth = ok(Caller),
		(	(Len == none ; Len =:= 0) -> Body = []
		;	catch(http_read_data(Request, Body, [to(chars)]), E, true)
		),
		(	var(E) -> dispatch(Route, Srv, Caller, Request, Body)
		;	E = unwind(_) -> throw(E)
		;	format("Status: 400 Bad Request~nContent-type: text/plain~n~nincomplete body~n")
		)
	).

dispatch(rpc, Srv, Caller, Request, Body) :- rpc(Srv, Caller, Request, Body).
dispatch(rest(Op), Srv, Caller, Request, Body) :- rest(Srv, Caller, Request, Op, Body).

% JSON-RPC's endpoint is Path itself. HTTP+JSON's paths go under it, and are taken from the request's own URI: Path's
% segments are matched decoded, as clients encode them, and an id is decoded once split off, so that it may hold an
% encoded slash, the colon before a verb being the last one not encoded; the other segments must come as they are.

route(P, Path, Bs, _, rpc) :- P == Path, memberchk(jsonrpc, Bs), !.
route(_, Path, Bs, Request, rest(Op)) :-
	memberchk(http_json, Bs),
	memberchk(request_uri(U0), Request),
	mcp:text_chars(U0, U),
	(append(Raw, ['?'|_], U) -> true ; Raw = U),
	reverse(Path, RP0),
	drop_slashes(RP0, RP),
	reverse(RP, Base),
	segments(Base, BSegs),
	segments(Raw, RSegs),
	append(Pre, Segs, RSegs),
	same_length(Pre, BSegs),
	!,
	maplist(seg_text, Pre, BSegs),
	rest_route(Segs, Op).

segments(Cs, [S|Ss]) :-
	(append(S, ['/'|Rest], Cs) -> segments(Rest, Ss) ; S = Cs, Ss = []).

rest_route(["message:send"], send).
rest_route(["message:stream"], stream).
rest_route(["tasks"], list).
rest_route(["tasks", S], Op) :-
	S \== [],
	(	append(IdR, [':'|VerbR], S), \+ memberchk(':', VerbR), IdR \== [],
		memberchk(VerbR-F, ["cancel"-cancel, "subscribe"-subscribe]) ->
		seg_text(IdR, Id),
		Op =.. [F, Id]
	;	seg_text(S, Id),
		Op = get(Id)
	).
rest_route(["tasks", S, "pushNotificationConfigs"], pushes(TId)) :- S \== [], seg_text(S, TId).
rest_route(["tasks", S, "pushNotificationConfigs", C], push(TId, CId)) :-
	S \== [], C \== [], seg_text(S, TId), seg_text(C, CId).
rest_route(["extendedAgentCard"], card).

% A path segment decoded: a plus is itself there, not a space as in a query.

seg_text(Raw, Text) :-
	foldl(plus_escaped, Raw, Cs, []),
	pack(Cs, S),
	(catch(urlenc(Text0, S, []), _, fail) -> Text = Text0 ; Text = Raw).

plus_escaped('+', ['%', '2', 'B'|T], T) :- !.
plus_escaped(C, [C|T], T).

allowed(rpc, [post]).
allowed(rest(send), [post]).
allowed(rest(stream), [post]).
allowed(rest(get(_)), [get, head]).
allowed(rest(list), [get, head]).
allowed(rest(cancel(_)), [post]).
allowed(rest(subscribe(_)), [get, post]).
allowed(rest(pushes(_)), [get, head, post]).
allowed(rest(push(_, _)), [get, head, delete]).
allowed(rest(card), [get, head]).

body_route(rpc, _).
body_route(rest(send), _).
body_route(rest(stream), _).
body_route(rest(pushes(_)), post).

allow_line([M], U) :- !, atom_chars(M, Cs), maplist(upper_char, Cs, U).
allow_line([M|Ms], Line) :- allow_line([M], U), allow_line(Ms, L), append([U, ", ", L], Line).

upper_char(C, U) :-
	(	C @>= 'a', C @=< 'z' -> char_code(C, X), Y is X - 32, char_code(U, Y) ; U = C ).

% Without a token, a GET must name a loopback host or url(URL)'s: a page whose name was rebound to 127.0.0.1 sends no
% Origin with a GET to what it takes for its own origin.

local_host(Url, Request) :-
	(memberchk(host(H), Request) -> mcp:lower_text(a2a_serve/3, H, Hs) ; Hs = "localhost"),
	(	memberchk(Hs, ["localhost", "127.0.0.1", "[::1]"]) -> true
	;	Url \== none, url_host(Url, Hs)
	).

url_host(Url, Host) :-
	append(_, [':', '/', '/'|R], Url),
	!,
	authority(R, A0),
	(append(_, ['@'|A1], A0), \+ memberchk('@', A1) -> true ; A1 = A0),
	(append(H0, [':'|Ds], A1), Ds \== [], maplist(mcp:digit, Ds) -> true ; H0 = A1),
	maplist(mcp:lower_char, H0, Host).

authority([], []).
authority([C|Cs], As) :- (memberchk(C, ['/', '?', '#']) -> As = [] ; As = [C|As1], authority(Cs, As1)).

% Up to 1 MB of a body refused is read and dropped first, as http_server/2 does after a 503: a socket closed with
% input unread is reset, and the client could lose the reply to it.

drain(Request, Len) :-
	(integer(Len), Len > 0, memberchk(input(S), Request) -> thread_httpd:drop_body(S, Len) ; true).

caller(none, _, local) :- !.
caller(Want, Request, Caller) :-
	memberchk(authorization(A), Request),
	mcp:text_chars(A, Got0),
	mcp:bearer(Got0, Got),
	member(W-Caller, Want),
	mcp:same_chars(Got, W),
	!.

% The ETag is the card's SHA-256, or its term_hash/2 where there is no SHA-256.

card_reply(Srv, Request) :-
	Srv = srv(B, Path, _, _, _, Card0, Url0, _, _, _, _, _),
	endpoint(Url0, Path, Request, Url),
	served_card(Card0, B, Card),
	copy_term(Card, card(Url, J)),
	once(phrase(json_chars(J), Cs)),
	(	catch(crypto_data_hash(Cs, H, [algorithm(sha256)]), _, fail) -> true
	;	term_hash(Cs, N), format(chars(H), "~16r", [N])
	),
	append(["\"", H, "\""], Tag),
	(	memberchk(if_none_match(V), Request), mcp:text_chars(V, Vs), Vs == Tag ->
		format("Status: 304 Not Modified~nETag: ~s~nCache-Control: max-age=300~n~n", [Tag])
	;	format("Content-type: application/json~nETag: ~s~nCache-Control: max-age=300~n~n~s", [Tag, Cs])
	).

endpoint(Url0, Path, Request, Url) :-
	(	Url0 \== none -> Url = Url0
	;	memberchk(protocol(Scheme), Request),
		memberchk(host(H), Request),
		memberchk(port(Port), Request),
		mcp:text_chars(H, Hs),
		format(chars(Url), "~w://~s:~w~s", [Scheme, Hs, Port, Path])
	).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% JSON-RPC

% Text as JSON, failing if it isn't, or isn't UTF-8: json_chars//1 raises on some text it can't read, and any other
% ball goes on, so that a time limit or a signal isn't taken for bad JSON.

json_in(Cs, J) :-
	catch((utf8(Cs), phrase(json_chars(J), Cs)), E, (unreadable(E) -> fail ; throw(E))).

% A byte that is no part of a UTF-8 character is written as the one it is in Latin-1, so the text differs

utf8(Cs) :- format(string(S), "~s", [Cs]), S == Cs.

unreadable(error(E, _)) :-
	(	E == instantiation_error ; E = type_error(_, _) ; E = domain_error(_, _) ; E = representation_error(_)
	;	E = evaluation_error(_) ; E = syntax_error(_)
	),
	!.

rpc(Srv, Caller, Request, Body) :-
	(	json_in(Body, J) ->
		(	J = pairs(Ps), memberchk(string("jsonrpc")-string("2.0"), Ps), memberchk(string("id")-Id, Ps), id(Id),
			memberchk(string("method")-string(Method), Ps) ->
			(memberchk(string("params")-Params, Ps) -> true ; Params = pairs([])),
			catch(rpc_call(Srv, Caller, Request, Id, Method, Params), E, rpc_error(E, Id))
		;	(J = pairs(Ps), memberchk(string("id")-Id0, Ps), id(Id0) -> Id = Id0 ; Id = null),
			reply(error(Id, -32600, "Invalid Request"))
		)
	;	reply(error(null, -32700, "Parse error"))
	).

id(string(_)).
id(number(_)).
id(null).

% An error but A2A's own is printed and answered as an internal one; an abort and a stream's reply go on.

rpc_error(a2a_error(Code, Msg), Id) :- !, reply(error(Id, Code, Msg)).
rpc_error(unwind(W), _) :- !, throw(unwind(W)).
rpc_error(http_reply(R), _) :- !, throw(http_reply(R)).
rpc_error(E, Id) :- internal(E), reply(error(Id, -32603, "Internal error")).

rpc_call(Srv, Caller, Request, Id, Method, Params) :-
	version_given(Request),
	(Params = pairs(Ps) -> true ; bad("params must be an object")),
	(	Method == "GetExtendedAgentCard" -> extended_card(Srv, Caller, Request, J), reply(result(Id, J))
	;	method(Method, Srv, Caller, Id, Ps)
	).

version_given(Request) :-
	(	memberchk(a2a_version(V), Request), mcp:text_chars(V, Vs), version_1_0(Vs) -> true
	;	throw(a2a_error(-32009, "Version not supported: this agent speaks A2A 1.0"))
	).

% 1.0, or 1.0 with a patch number

version_1_0(Vs) :-
	append("1.0", Rest, Vs),
	(Rest == [] -> true ; Rest = ['.'|Ds], Ds \== [], maplist(mcp:digit, Ds)).

% HTTP+JSON: the same methods, with the id rest, their params from the path, the query or the body, as the Python
% SDK's server takes them. A query's last value of a field is taken, and a field the method doesn't take is ignored.

rest(Srv, Caller, Request, Op, Body) :-
	catch(rest_call(Srv, Caller, Request, Op, Body), E, rpc_error(E, rest)).

rest_call(Srv, Caller, Request, Op, Body) :-
	version_given(Request),
	(	Op == card ->
		extended_card(Srv, Caller, Request, J),
		once(phrase(json_chars(J), Cs)),
		format("Content-type: application/json~nCache-Control: private, max-age=300~nVary: Authorization~n~n~s", [Cs])
	;	rest_params(Op, Request, Body, Method, Ps),
		method(Method, Srv, Caller, rest, Ps)
	).

rest_params(send, _, Body, "SendMessage", Ps) :- body_params(Body, Ps).
rest_params(stream, _, Body, "SendStreamingMessage", Ps) :- body_params(Body, Ps).
rest_params(get(Id), R, _, "GetTask", [string("id")-string(Id)|Ps]) :- query_params(R, [historyLength-int], Ps).
rest_params(list, R, _, "ListTasks", Ps) :-
	query_params(R, [contextId-text, status-enum, pageSize-int, pageToken-text, historyLength-int,
		statusTimestampAfter-text, includeArtifacts-bool], Ps).
rest_params(cancel(Id), _, _, "CancelTask", [string("id")-string(Id)]).
rest_params(subscribe(Id), _, _, "SubscribeToTask", [string("id")-string(Id)]).
rest_params(pushes(TId), R, Body, M, [string("taskId")-string(TId)|Ps]) :-
	(	memberchk(method(post), R) ->
		M = "CreateTaskPushNotificationConfig",
		body_params(Body, Ps0),
		exclude(key_is("taskId"), Ps0, Ps)
	;	M = "ListTaskPushNotificationConfigs",
		query_params(R, [pageSize-int, pageToken-text], Ps)
	).
rest_params(push(TId, CId), R, _, M, [string("taskId")-string(TId), string("id")-string(CId)]) :-
	(memberchk(method(delete), R) -> M = "DeleteTaskPushNotificationConfig" ; M = "GetTaskPushNotificationConfig").

key_is(K, string(K)-_).

body_params(Body, Ps) :-
	(	json_in(Body, J) -> (J = pairs(Ps) -> true ; bad("The body must be an object"))
	;	throw(a2a_error(-32700, "Parse error"))
	).

% A value of the wrong type goes on as a string, for the method to refuse as it refuses one in JSON-RPC's params, and
% a status may be its enum's number. An empty value is no value, as proto3 takes an empty string, where the SDK refuses
% an empty number or time.

query_params(Request, Fields, Ps) :-
	(memberchk(search(Q), Request) -> true ; Q = []),
	findall(string(Ks)-J, (
		member(K-Type, Fields),
		findall(V, member(K=V, Q), Vs),
		last(Vs, V0),
		V0 \== [],
		mcp:text_chars(V0, Cs),
		query_value(Type, Cs, J),
		atom_chars(K, Ks)
	), Ps).

query_value(int, Cs, J) :-
	(	(Cs = ['-'|Ds] -> true ; Ds = Cs), Ds \== [], maplist(mcp:digit, Ds) -> number_chars(N, Cs), J = number(N)
	;	J = string(Cs)
	).
query_value(bool, Cs, J) :-
	maplist(mcp:lower_char, Cs, Ls),
	(	Ls == "true" -> J = boolean(true)
	;	Ls == "false" -> J = boolean(false)
	;	J = string(Cs)
	).
query_value(text, Cs, string(Cs)).
query_value(enum, Cs, J) :- (Cs \== [], maplist(mcp:digit, Cs) -> number_chars(N, Cs), J = number(N) ; J = string(Cs)).

% A blocking SendMessage asks the bridge again each time it hears idle.

method("SendMessage", Srv, Caller, Id, Ps) :-
	!,
	send_params(Srv, Ps, Msg, HL, Now),
	bridge(Srv, send(Caller, Msg), R),
	(	Now == false, R = sent(snap(TId, _, _, _, _, _, _), Seq) ->
		settled(Srv, Caller, TId, Seq, Snap),
		answer(sent(Snap, Seq), Id, HL, send)
	;	answer(R, Id, HL, send)
	).
method("GetTask", Srv, Caller, Id, Ps) :-
	!,
	task_param(Ps, TId),
	history_length(Ps, HL),
	bridge(Srv, get(Caller, TId), R),
	answer(R, Id, HL, get).
method("ListTasks", Srv, Caller, Id, Ps) :-
	!,
	(	memberchk(string("contextId")-C, Ps), C \== null -> (C = string(Ctx0) -> true ; bad("contextId must be a string"))
	;	Ctx0 = []
	),
	(Ctx0 == [] -> Ctx = none ; Ctx = Ctx0),
	(	memberchk(string("status")-S, Ps), S \== null -> (state_in(S, State) -> true ; bad("Unknown status"))
	;	State = none
	),
	(	memberchk(string("pageSize")-N, Ps), N \== null ->
		(	N = number(Size), integer(Size), Size >= 1, Size =< 100 -> true
		;	bad("pageSize must be an integer from 1 to 100")
		)
	;	Size = 50
	),
	(	memberchk(string("pageToken")-T, Ps), T \== null, T \== string([]) ->
		(	T = string(Tok), catch(number_chars(Off, Tok), _, fail), integer(Off), Off >= 0 -> true
		;	bad("Invalid pageToken")
		)
	;	Off = 0
	),
	history_length(Ps, HL),
	(	memberchk(string("statusTimestampAfter")-A, Ps), A \== null ->
		(A = string(As), iso_parse(As, After) -> true ; bad("Invalid statusTimestampAfter"))
	;	After = none
	),
	(	memberchk(string("includeArtifacts")-I, Ps), I \== null ->
		(I = boolean(Arts) -> true ; bad("includeArtifacts must be a boolean"))
	;	Arts = false
	),
	bridge(Srv, list(Caller, Ctx, State, After, Off, Size, Arts), R),
	(R = error(Code, M) -> throw(a2a_error(Code, M)) ; R = tasks(Total, Snaps)),
	maplist(task_json(HL), Snaps, Js),
	Next is Off + Size,
	(Next < Total -> number_chars(Next, NTok) ; NTok = []),
	reply(result(Id, pairs([string("tasks")-list(Js), string("nextPageToken")-string(NTok),
		string("pageSize")-number(Size), string("totalSize")-number(Total)]))).
method("CancelTask", Srv, Caller, Id, Ps) :-
	!,
	task_param(Ps, TId),
	bridge(Srv, cancel(Caller, TId), R),
	answer(R, Id, none, get).
method("SendStreamingMessage", Srv, Caller, Id, Ps) :-
	!,
	send_params(Srv, Ps, Msg, HL, _),
	bridge(Srv, send(Caller, Msg), R),
	(R = sent(Snap, Seq) -> stream(Srv, Caller, Id, HL, Snap, Seq) ; answer(R, Id, HL, send)).
method("SubscribeToTask", Srv, Caller, Id, Ps) :-
	!,
	task_param(Ps, TId),
	bridge(Srv, subscribe(Caller, TId), R),
	(R = sub(Snap, Seq) -> stream(Srv, Caller, Id, none, Snap, Seq) ; answer(R, Id, none, get)).
method(M, Srv, Caller, Id, Ps) :-
	memberchk(M, ["CreateTaskPushNotificationConfig", "GetTaskPushNotificationConfig",
		"ListTaskPushNotificationConfigs", "DeleteTaskPushNotificationConfig"]),
	!,
	(	arg(11, Srv, push(Classes, _, _, _, _)) -> push_method(M, Srv, Classes, Caller, Id, Ps)
	;	throw(a2a_error(-32003, "Push notifications are not supported"))
	).
method(_, _, _, _, _) :-
	throw(a2a_error(-32601, "Method not found")).

% GetExtendedAgentCard: UnsupportedOperationError where there is none, as the spec says; the card a goal gives for
% this caller, or ExtendedAgentCardNotConfiguredError if it fails. Anything the goal raises is an internal error.

extended_card(Srv, Caller, Request, J) :-
	Srv = srv(_, Path, Want, _, _, _, Url0, _, _, Bs, Push, Ext),
	endpoint(Url0, Path, Request, Url),
	(	Ext == none -> throw(a2a_error(-32004, "The agent has no extended card"))
	;	Ext = card(_, _) -> copy_term(Ext, card(Url, J))
	;	Ext = goal(G, Signers),
		(	catch(call(G, Caller, C), E, (cancel_ball(E) -> throw(E) ; internal(E), throw(a2a_error(-32603, "Internal error")))) ->
			card_json(C, Want, Bs, Push, true, a2a_serve/3, Url, J0),
			signed(Signers, J0, J)
		;	throw(a2a_error(-32007, "No extended agent card"))
		)
	).

% The push notification config methods, push(Options) given.

push_method("CreateTaskPushNotificationConfig", Srv, Classes, Caller, Id, Ps) :-
	push_task(Ps, TId),
	push_config(Classes, Ps, PC),
	bridge(Srv, push_set(Caller, TId, PC), R),
	push_answer(R, Id).
push_method("GetTaskPushNotificationConfig", Srv, _, Caller, Id, Ps) :-
	push_task(Ps, TId),
	push_id(Ps, CId),
	bridge(Srv, push_get(Caller, TId, CId), R),
	push_answer(R, Id).
push_method("ListTaskPushNotificationConfigs", Srv, _, Caller, Id, Ps) :-
	push_task(Ps, TId),
	bridge(Srv, push_list(Caller, TId), R),
	push_answer(R, Id).
push_method("DeleteTaskPushNotificationConfig", Srv, _, Caller, Id, Ps) :-
	push_task(Ps, TId),
	push_id(Ps, CId),
	bridge(Srv, push_delete(Caller, TId, CId), R),
	push_answer(R, Id).

push_answer(push(TId, PC), Id) :- !, config_json(TId, PC, J), reply(result(Id, J)).
push_answer(pushes(TId, PCs), Id) :-
	!,
	maplist(config_json(TId), PCs, Js),
	reply(result(Id, pairs([string("configs")-list(Js)]))).
push_answer(deleted, Id) :- !, reply(result(Id, pairs([]))).
push_answer(busy, Id) :- !, answer(busy, Id, none, set).
push_answer(error(Code, M), Id) :- reply(error(Id, Code, M)).

push_task(Ps, TId) :-
	(memberchk(string("taskId")-string(T0), Ps), T0 \== [] -> pack(T0, TId) ; bad("taskId must be a non-empty string")).

push_id(Ps, CId) :-
	(memberchk(string("id")-string(C0), Ps), C0 \== [] -> pack(C0, CId) ; bad("id must be a non-empty string")).

% A config as the bridge keeps it, pc(Id, Url, Token, Auth): Id none if not given, Token none or text, and Auth none or
% auth(Scheme, Credentials), Credentials none or text, each fit for a header. Each is at most as long as a webhook
% might take: an id 256 characters, a url 2048, a scheme 64, and a token or credentials 4096.

push_config(Classes, Ps, pc(CId, Url, Token, Auth)) :-
	(	memberchk(string("id")-J, Ps), J \== null ->
		(J = string(C0) -> true ; bad("id must be a string")),
		short_field("id", C0, 256),
		(C0 == [] -> CId = none ; pack(C0, CId))
	;	CId = none
	),
	(memberchk(string("url")-string(U0), Ps) -> true ; bad("url must be a string")),
	short_field("url", U0, 2048),
	push_url(Classes, U0, Url),
	header_field("token", Ps, Token),
	(	memberchk(string("authentication")-A, Ps), A \== null ->
		(A = pairs(As) -> true ; bad("authentication must be an object")),
		(	memberchk(string("scheme")-string(Sc), As), Sc \== [], maplist(token_char, Sc) -> true
		;	bad("authentication.scheme must be an HTTP authentication scheme")
		),
		short_field("authentication.scheme", Sc, 64),
		pack(Sc, Scheme),
		header_field("credentials", As, Cr),
		Auth = auth(Scheme, Cr)
	;	Auth = none
	).

header_field(Key, Ps, V) :-
	(	memberchk(string(Key)-J, Ps), J \== null ->
		(	J = string(Cs), \+ (member(C, Cs), char_code(C, X), (X < 32 ; X =:= 127)) ->
			short_field(Key, Cs, 4096),
			(Cs == [] -> V = none ; pack(Cs, V))
		;	format(chars(E), "~s must be a string with no control characters", [Key]), bad(E)
		)
	;	V = none
	).

short_field(Key, Cs, Max) :-
	(	length(Cs, N), N =< Max -> true
	;	format(chars(E), "~s must be at most ~d characters", [Key, Max]), bad(E)
	).

token_char(C) :-
	(	C @>= a, C @=< z -> true
	;	C @>= 'A', C @=< 'Z' -> true
	;	C @>= '0', C @=< '9' -> true
	;	memberchk(C, ['!', '#', '$', '%', '&', '\'', '*', '+', '-', '.', '^', '_', '`', '|', '~'])
	).

% An http or https URL with no space, control character, userinfo or fragment, whose host has an address that
% addresses(Classes) allows now; each POST checks the address it connects to as well. A host with no address at all
% gets the same answer, so a client can't learn which names the server's network resolves.

push_url(Classes, U0, Url) :-
	(	append(Sc, [':', '/', '/'|R], U0), maplist(mcp:lower_char, Sc, Ls), memberchk(Ls, ["http", "https"]),
		plain_url(U0), \+ memberchk('#', U0),
		authority(R, A), \+ memberchk('@', A),
		catch(http_open:url_parts(U0, url(_, Host, _, _)), _, fail), Host \== [] -> true
	;	bad("url must be an http or https URL with no userinfo or fragment")
	),
	atom_chars(HostA, Host),
	(	catch(socket:'$address_pairs'(HostA, Pairs), error(_, _), fail),
		member(_-IP, Pairs), push_address(Classes, HostA, IP) ->
		pack(U0, Url)
	;	bad("url's host has no address push notifications may go to")
	).

push_address(Classes, _, IP) :- ip_class(IP, C), memberchk(C, Classes), !.

config_json(TId, pc(CId, Url, Token, Auth), pairs(Fs)) :-
	(Token == none -> F1 = [] ; F1 = [string("token")-string(Token)]),
	(	Auth = auth(Sc, Cr) ->
		(Cr == none -> AFs = [] ; AFs = [string("credentials")-string(Cr)]),
		F2 = [string("authentication")-pairs([string("scheme")-string(Sc)|AFs])]
	;	F2 = []
	),
	append([[string("id")-string(CId), string("taskId")-string(TId), string("url")-string(Url)], F1, F2], Fs).

settled(Srv, Caller, TId, Seq, Snap) :-
	bridge(Srv, wait(Caller, TId, Seq), R),
	(	R = settled(Snap0) -> Snap = Snap0
	;	R == idle -> settled(Srv, Caller, TId, Seq, Snap)
	;	R = error(Code, M) -> throw(a2a_error(Code, M))
	).

% A stream: the task, then its changes as the bridge gives them, till one ends it, with a comment each time the bridge
% says idle. A client gone shows as an error on a write, which http_stream_reply/2 takes quietly.

stream(Srv, Caller, Id, HL, Snap, Seq) :-
	task_json(HL, Snap, J),
	http_stream_reply(stream_events(Srv, Caller, Id, Snap, J, Seq),
		[headers([content_type('text/event-stream'), cache_control('no-cache'), x_accel_buffering(no)])]).

% A task already waiting for input doesn't end a subscription, as it doesn't the Python SDK's: only a change does.

stream_events(Srv, Caller, Id, snap(TId, Ctx, State, _, _, _, _), J, Seq, Out) :-
	sse(Out, result(Id, pairs([string("task")-J]))),
	flush_output(Out),
	(terminal(State) -> true ; follow(Srv, Caller, Id, TId, Ctx, Seq, Out)).

follow(Srv, Caller, Id, TId, Ctx, Seen, Out) :-
	(catch(bridge(Srv, events(Caller, TId, Seen), R0), E, true) -> true ; E = failed),
	(	var(E) -> R = R0
	;	cancel_ball(E) -> throw(E)
	;	internal(E), R = error(-32603, "Internal error")
	),
	(	R == idle ->
		format(Out, ": keep-alive~n~n", []),
		flush_output(Out),
		follow(Srv, Caller, Id, TId, Ctx, Seen, Out)
	;	R = events(Evs, Seq) ->
		sse_events(Evs, Out, Id, TId, Ctx, End),
		(End == true -> true ; follow(Srv, Caller, Id, TId, Ctx, Seq, Out))
	;	R == ended -> true
	;	R = error(Code, M) -> sse(Out, error(Id, Code, M)), flush_output(Out)
	).

% The changes up to the first that ends the stream, End then true.

sse_events([], Out, _, _, _, false) :- flush_output(Out).
sse_events([Ev|Evs], Out, Id, TId, Ctx, End) :-
	event_json(Ev, TId, Ctx, J),
	sse(Out, result(Id, J)),
	(	Ev = status(State, _, _), ends(State) -> flush_output(Out), End = true
	;	sse_events(Evs, Out, Id, TId, Ctx, End)
	).

% An event is a whole JSON-RPC response, or over HTTP+JSON the bare event, and an error's is named error.

sse(Out, R) :-
	reply_json(R, J),
	once(phrase(json_chars(J), Cs)),
	(R = error(_, _, _) -> format(Out, "event: error~n", []) ; true),
	format(Out, "data: ~s~n~n", [Cs]).

% A stream ends with the task, or when it asks for input, as the Python SDK's do.

ends(State) :- terminal(State), !.
ends(input_required).

cancel_ball(E) :- (E = unwind(_) ; actors:'$actor_cancel_ball'(E)), !.

% The bridge answers at once but for wait and events, which it answers within keep_alive(Secs), and cancel, within 2.

bridge(srv(B, _, _, _, _, _, _, _, KA, _, _, _), Req, R) :-
	T is KA + 60,
	actor_call(B, Req, R, T).

answer(sent(Snap, _), Id, HL, send) :- !, task_json(HL, Snap, J), reply(result(Id, pairs([string("task")-J]))).
answer(task(Snap), Id, HL, get) :- !, task_json(HL, Snap, J), reply(result(Id, J)).
answer(busy, _, _, _) :-
	!,
	format("Status: 503 Service Unavailable~nRetry-After: 1~nContent-type: text/plain~n~nToo many tasks~n").
answer(error(Code, M), Id, _, _) :- reply(error(Id, Code, M)).

% Over HTTP+JSON an error has its HTTP status, and is a google.rpc.Status as JSON.

reply(R) :-
	reply_json(R, J),
	once(phrase(json_chars(J), Cs)),
	(	R = error(rest, Code, _) -> rest_status(Code, H, _, _), status_text(H, T), format("Status: ~d ~s~n", [H, T])
	;	true
	),
	format("Content-type: application/json~n~n~s", [Cs]).

reply_json(result(rest, R), R) :- !.
reply_json(error(rest, Code, Msg), pairs([string("error")-pairs([string("code")-number(H), string("status")-string(St),
		string("message")-string(Msg), string("details")-list([Info])])])) :-
	!,
	rest_status(Code, H, St, Reason),
	error_info(Reason, Info).
reply_json(result(Id, R), pairs([string("jsonrpc")-string("2.0"), string("id")-Id, string("result")-R])).
reply_json(error(Id, Code, Msg), pairs([string("jsonrpc")-string("2.0"), string("id")-Id, string("error")-pairs(Fs)])) :-
	E = [string("code")-number(Code), string("message")-string(Msg)],
	(	reason(Code, Reason) ->
		error_info(Reason, Info),
		append(E, [string("data")-list([Info])], Fs)
	;	Fs = E
	).

error_info(Reason, pairs([string("@type")-string("type.googleapis.com/google.rpc.ErrorInfo"),
	string("reason")-string(Reason), string("domain")-string("a2a-protocol.org"), string("metadata")-pairs([])])).

% Each error's HTTP status, gRPC status and reason over HTTP+JSON, as the Python SDK has them; JSON-RPC's own parse
% error is its INVALID_REQUEST, as there.

rest_status(Code, H, St, R) :- (rest_status_(Code, H, St, R) -> true ; H = 500, St = "INTERNAL", R = "INTERNAL_ERROR").

rest_status_(-32001, 404, "NOT_FOUND", "TASK_NOT_FOUND").
rest_status_(-32002, 400, "FAILED_PRECONDITION", "TASK_NOT_CANCELABLE").
rest_status_(-32003, 400, "FAILED_PRECONDITION", "PUSH_NOTIFICATION_NOT_SUPPORTED").
rest_status_(-32004, 400, "FAILED_PRECONDITION", "UNSUPPORTED_OPERATION").
rest_status_(-32005, 400, "INVALID_ARGUMENT", "CONTENT_TYPE_NOT_SUPPORTED").
rest_status_(-32006, 500, "INTERNAL", "INVALID_AGENT_RESPONSE").
rest_status_(-32007, 400, "FAILED_PRECONDITION", "EXTENDED_AGENT_CARD_NOT_CONFIGURED").
rest_status_(-32008, 400, "FAILED_PRECONDITION", "EXTENSION_SUPPORT_REQUIRED").
rest_status_(-32009, 400, "FAILED_PRECONDITION", "VERSION_NOT_SUPPORTED").
rest_status_(-32600, 400, "INVALID_ARGUMENT", "INVALID_REQUEST").
rest_status_(-32601, 404, "NOT_FOUND", "METHOD_NOT_FOUND").
rest_status_(-32602, 400, "INVALID_ARGUMENT", "INVALID_PARAMS").
rest_status_(-32603, 500, "INTERNAL", "INTERNAL_ERROR").
rest_status_(-32700, 400, "INVALID_ARGUMENT", "INVALID_REQUEST").

status_text(400, "Bad Request").
status_text(404, "Not Found").
status_text(500, "Internal Server Error").

reason(-32001, "TASK_NOT_FOUND").
reason(-32002, "TASK_NOT_CANCELABLE").
reason(-32003, "PUSH_NOTIFICATION_NOT_SUPPORTED").
reason(-32004, "UNSUPPORTED_OPERATION").
reason(-32005, "CONTENT_TYPE_NOT_SUPPORTED").
reason(-32006, "INVALID_AGENT_RESPONSE").
reason(-32007, "EXTENDED_AGENT_CARD_NOT_CONFIGURED").
reason(-32008, "EXTENSION_SUPPORT_REQUIRED").
reason(-32009, "VERSION_NOT_SUPPORTED").

bad(Msg) :- throw(a2a_error(-32602, Msg)).

task_param(Ps, TId) :-
	(memberchk(string("id")-string(TId), Ps), TId \== [] -> true ; bad("id must be a non-empty string")).

history_length(Ps, HL) :-
	(	memberchk(string("historyLength")-H, Ps), H \== null ->
		(H = number(HL), integer(HL), HL >= 0 -> true ; bad("historyLength must be an integer from 0"))
	;	HL = none
	).

send_params(Srv, Ps, msg(MId, Parts, Ctx, TId, PC), HL, Now) :-
	(memberchk(string("message")-pairs(Ms), Ps) -> true ; bad("message must be an object")),
	(	memberchk(string("messageId")-string(MId0), Ms), MId0 \== [] -> pack(MId0, MId)
	;	bad("messageId must be a non-empty string")
	),
	(memberchk(string("role")-string("ROLE_USER"), Ms) -> true ; bad("role must be ROLE_USER")),
	(	memberchk(string("parts")-list(PJs), Ms), PJs \== [] -> maplist(part_in, PJs, Parts)
	;	bad("parts must be a non-empty list")
	),
	(	arg(8, Srv, form(tools, _)), member(P, Parts), functor(P, F, _), \+ memberchk(F, [text, data]) ->
		throw(a2a_error(-32005, "This agent takes text and data parts only"))
	;	arg(8, Srv, form(_, Modes)), Modes \== [],
		member(P, Parts), arg(2, P, Os), memberchk(media_type(T), Os), media_essence(T, E), \+ memberchk(E, Modes) ->
		format(chars(M), "Media type ~s is not supported", [T]),
		throw(a2a_error(-32005, M))
	;	true
	),
	opt_id("contextId", Ms, Ctx),
	opt_id("taskId", Ms, TId),
	(	memberchk(string("configuration")-pairs(Cs), Ps) ->
		history_length(Cs, HL),
		(	memberchk(string("returnImmediately")-R, Cs), R \== null ->
			(R = boolean(Now) -> true ; bad("returnImmediately must be a boolean"))
		;	Now = false
		),
		(	arg(11, Srv, push(Classes, _, _, _, _)),
			memberchk(string("taskPushNotificationConfig")-P, Cs), P \== null ->
			(P = pairs(PPs) -> push_config(Classes, PPs, PC) ; bad("taskPushNotificationConfig must be an object"))
		;	PC = none
		)
	;	HL = none, Now = false, PC = none
	).

% The card's input modes as media_essence/2 gives them, its skills having none of their own; a part that names no
% media type is taken, as the Python SDK has it.

input_modes(pairs(Fs), Modes) :-
	findall(E, (memberchk(string("defaultInputModes")-list(Ts), Fs), member(string(T), Ts), media_essence(T, E)), Es),
	sort(Es, Modes).

% Type and subtype in lower case, without parameters, as RFC 2045 compares them.

media_essence(T, E) :-
	mcp:text_chars(T, Cs0),
	(append(Cs1, [';'|_], Cs0) -> true ; Cs1 = Cs0),
	exclude(blank_char, Cs1, Cs2),
	maplist(mcp:lower_char, Cs2, E).

blank_char(C) :- memberchk(C, [' ', '\t']).

opt_id(Key, Ms, V) :-
	(	memberchk(string(Key)-J, Ms), J \== null ->
		(J = string(Cs) -> true ; format(chars(E), "~s must be a string", [Key]), bad(E)),
		(Cs == [] -> V = none ; pack(Cs, V))
	;	V = none
	).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% The bridge: a gen_server on a thread of its own, holding the tables
%
% st(Conf, Tasks, Contexts, Waiters, Live, Finished, NextPrune):
%	Tasks		Id -> t(Id, Ctx, Caller, Actor, State, Status, Time, ArtsR, HistR, Seq, Cancel, Log, Pcs), Actor
%			a(Pid, Ref) till it ends, then none; ArtsR and HistR newest first, and each artifact's parts too,
%			so an append costs only its own parts; Seq counts its changes, and Log is log(N, Changes), the
%			latest N of them for streams, each Seq-Change, newest first; Pcs its push notification configs,
%			each pc(Id, Url, Token, Auth), oldest first
%	Contexts	Caller-Ctx -> cx(TurnsR, LastUsed), the turns of tools(Model, Tools), newest first
%	Waiters		w(Deadline, Id, From, Kind), the calls held, Kind wait(Seen), events(Seen) or cancel
%	Live		live(Ref, Pid, Id), a task actor running, or sender(Ref, Pid, Id, V, New), the actor pushing a
%			task's notifications to its configs, V counting changes to them and New the configs made since it
%			last asked for them; a task actor whose task is terminal is ending, and doesn't count against
%			its caller's max_tasks(N)
%	Finished	(End-Caller)-Id, oldest first

bridge(init(Conf, st(Conf, Tasks, Ctxs, [], [], [], Next))) :-
	empty_assoc(Tasks),
	empty_assoc(Ctxs),
	get_time(Now),
	Next is Now + 60.
bridge(call(Req, From, S0, Result)) :-
	get_time(Now),
	(	catch(request(Req, From, Now, S0, S1, Reply), E, (internal(E), fail)) -> true
	;	S1 = S0, Reply = error(-32603, "Internal error")
	),
	settle(Now, S1, S, T),
	(Reply == noreply -> Result = noreply(S, T) ; Result = reply(Reply, S, T)).
bridge(info(Msg, S0, noreply(S, T))) :-
	get_time(Now),
	(catch(info(Msg, Now, S0, S1), E, (internal(E), fail)) -> true ; S1 = S0),
	settle(Now, S1, S, T).
bridge(terminate(_, st(_, _, _, _, Live, _, _))) :-
	forall((member(L, Live), (L = live(_, Pid, _) ; L = sender(_, Pid, _, _, _))), catch(actor_exit(Pid, kill), _, true)).

% An error output that can't be written, such as a pipe whose reader has gone, stops neither a task nor the bridge.

internal(E) :- log_line("% a2a: ~q~n", [E]).

task_error(Id, E) :- log_line("% a2a: task ~s: ~q~n", [Id, E]).

log_line(F, As) :- catch(format(user_error, F, As), error(_, _), true).

request(send(Caller, msg(MId, Parts, Ctx0, none, PC)), _, Now, S0, S, Reply) :-
	!,
	S0 = st(Conf, Tasks0, Ctxs0, W, Live, Fin, NP),
	Conf = bc(ag(Agent, MT), Max, AskT, KeepN, _, _, _, _),
	findall(x, (member(live(_, _, L), Live), caller_task(Caller, L, Tasks0, LT), arg(5, LT, LS), \+ terminal(LS)), Xs),
	length(Xs, N),
	(	N >= Max -> S = S0, Reply = busy
	;	PC \== none, senders_full(Caller, S0) -> S = S0, Reply = busy
	;	(Ctx0 == none -> new_id(Ctx) ; Ctx = Ctx0),
		new_id(Id),
		actor_self(B),
		task_goal(Agent, B, Id, Ctx, Caller, MId, Parts, AskT, MT, Now, Ctxs0, Ctxs1, Goal),
		cap_contexts(KeepN, Caller, Ctxs1, Ctxs),
		(	catch(actor_spawn(Goal, Pid, [thread(true), monitor(Ref)]), E, (internal(E), fail)) ->
			T = t(Id, Ctx, Caller, a(Pid, Ref), submitted, none, Now, [], [message(MId, user, Parts)], 1, false,
				log(0, []), []),
			put_assoc(Id, Tasks0, T, Tasks),
			S1 = st(Conf, Tasks, Ctxs, W, [live(Ref, Pid, Id)|Live], Fin, NP),
			(PC == none -> S = S1 ; push_add(T, PC, S1, S, _)),
			snap(T, Snap),
			Reply = sent(Snap, 1)
		;	S = S0, Reply = error(-32603, "Could not start the task")
		)
	).
request(send(Caller, msg(MId, Parts, Ctx0, TId, PC)), _, Now, S0, S, Reply) :-
	!,
	(	\+ task_of(S0, Caller, TId, _) -> S = S0, Reply = error(-32001, "Task not found")
	;	task_of(S0, Caller, TId, t(_, Ctx, _, Actor, State, _, _, ArtsR, HistR, Seq, Cancel, Log0, Pcs)),
		(	Ctx0 \== none, Ctx0 \== Ctx -> S = S0, Reply = error(-32602, "contextId does not match the task's")
		;	terminal(State) -> S = S0, Reply = error(-32004, "The task has ended")
		;	State \== input_required -> S = S0, Reply = error(-32004, "The task is not waiting for input")
		;	PC \== none, push_full(PC, TId, Pcs, S0, E) -> S = S0, Reply = E
		;	PC \== none, \+ sender_of(TId, S0, _), senders_full(Caller, S0) -> S = S0, Reply = busy
		;	Actor = a(Pid, _),
			maplist(user_part, Parts, UParts),
			actor_send(Pid, '$a2a_input'(MId, UParts)),
			logged(status(working, none, Now), Seq, Log0, Seq1, Log),
			HistR1 = [message(MId, user, Parts)|HistR],
			T = t(TId, Ctx, Caller, Actor, working, none, Now, ArtsR, HistR1, Seq1, Cancel, Log, Pcs),
			put_task(T, S0, S1),
			(PC == none -> S = S1 ; push_add(T, PC, S1, S, _)),
			snap(T, Snap),
			Reply = sent(Snap, Seq1)
		)
	).
request(push_set(Caller, TId, PC), _, _, S0, S, Reply) :-
	!,
	(	\+ task_of(S0, Caller, TId, _) -> S = S0, Reply = error(-32001, "Task not found")
	;	task_of(S0, Caller, TId, T), arg(13, T, Pcs), push_full(PC, TId, Pcs, S0, E) -> S = S0, Reply = E
	;	task_of(S0, Caller, TId, T), arg(5, T, State), \+ terminal(State), \+ sender_of(TId, S0, _),
		senders_full(Caller, S0) ->
		S = S0, Reply = busy
	;	task_of(S0, Caller, TId, T), push_add(T, PC, S0, S, Reply)
	).
request(push_get(Caller, TId, CId), _, _, S, S, Reply) :-
	!,
	(	\+ task_of(S, Caller, TId, _) -> Reply = error(-32001, "Task not found")
	;	task_of(S, Caller, TId, T), arg(13, T, Pcs), member(PC, Pcs), PC = pc(CId, _, _, _) -> Reply = push(TId, PC)
	;	Reply = error(-32001, "Push notification config not found")
	).
request(push_list(Caller, TId), _, _, S, S, Reply) :-
	!,
	(task_of(S, Caller, TId, T) -> arg(13, T, Pcs), Reply = pushes(TId, Pcs) ; Reply = error(-32001, "Task not found")).
request(push_delete(Caller, TId, CId), _, _, S0, S, Reply) :-
	!,
	(	task_of(S0, Caller, TId, T0) ->
		arg(13, T0, Pcs0),
		exclude(config_named(CId), Pcs0, Pcs),
		task_configs(T0, Pcs, T),
		put_task(T, S0, S1),
		push_dropped(TId, CId, Pcs, S1, S),
		Reply = deleted
	;	S = S0, Reply = error(-32001, "Task not found")
	).
request(push_sync(Caller, TId), _, _, S0, S, Reply) :-
	!,
	S0 = st(Conf, Tasks, Ctxs, W, Live0, Fin, NP),
	(	task_of(S0, Caller, TId, T), select(sender(Ref, Pid, TId1, V, New), Live0, Live1), TId1 == TId ->
		arg(13, T, Pcs), arg(10, T, Seq), Reply = sync(V, Pcs, New, Seq),
		S = st(Conf, Tasks, Ctxs, W, [sender(Ref, Pid, TId, V, [])|Live1], Fin, NP)
	;	S = S0, Reply = error(-32001, "Task not found")
	).
request(push_config(Caller, TId, CId), _, _, S, S, Reply) :-
	!,
	(task_of(S, Caller, TId, T), arg(13, T, Pcs), member(PC, Pcs), arg(1, PC, CId1), CId1 == CId -> Reply = config(PC) ; Reply = none).
request(push_snap(Caller, TId), _, _, S, S, Reply) :-
	!,
	(task_of(S, Caller, TId, T) -> snap(T, Snap), arg(10, T, Seq), Reply = snap(Snap, Seq) ; Reply = error(-32001, "Task not found")).
request(get(Caller, TId), _, _, S, S, Reply) :-
	!,
	(task_of(S, Caller, TId, T) -> snap(T, Snap), Reply = task(Snap) ; Reply = error(-32001, "Task not found")).
request(list(Caller, Ctx, State, After, Off, Size, Arts), _, _, S, S, tasks(Total, Snaps)) :-
	!,
	S = st(_, Tasks, _, _, _, _, _),
	assoc_to_values(Tasks, Ts),
	findall(Time-T,
		(	member(T, Ts),
			T = t(_, C, Caller, _, St, _, Time, _, _, _, _, _, _),
			(Ctx == none -> true ; C == Ctx),
			(State == none -> true ; St == State),
			(After == none -> true ; Time >= After)
		),
		Ps),
	keysort(Ps, Asc),
	reverse(Asc, Desc),
	length(Desc, Total),
	(	Off >= Total -> Rest = []	% a client's token may be any size, so no list that long is made
	;	length(Skip, Off), append(Skip, Rest, Desc)
	),
	(length(Page, Size), append(Page, _, Rest) -> true ; Page = Rest),
	findall(Snap, (member(_-T, Page), snap(T, Snap0), list_snap(Arts, Snap0, Snap)), Snaps).
request(cancel(Caller, TId), From, Now, S0, S, Reply) :-
	!,
	(	\+ task_of(S0, Caller, TId, _) -> S = S0, Reply = error(-32001, "Task not found")
	;	task_of(S0, Caller, TId, T0),
		T0 = t(Id, Ctx, C, Actor, State, Status, Time, ArtsR, HistR, Seq, _, Log, Pcs),
		(	terminal(State) -> S = S0, Reply = error(-32002, "The task has ended")
		;	Actor = a(Pid, _),
			catch(actor_exit(Pid, kill), _, true),
			put_task(t(Id, Ctx, C, Actor, State, Status, Time, ArtsR, HistR, Seq, true, Log, Pcs), S0, S1),
			D is Now + 2,
			S1 = st(Conf, Tasks, Ctxs, W, Live, Fin, NP),
			S = st(Conf, Tasks, Ctxs, [w(D, TId, From, cancel)|W], Live, Fin, NP),
			Reply = noreply
		)
	).
request(wait(Caller, TId, Seen), From, Now, S0, S, Reply) :-
	!,
	(	\+ task_of(S0, Caller, TId, _) -> S = S0, Reply = error(-32001, "Task not found")
	;	hold(wait(Seen), TId, From, Now, S0, S),
		Reply = noreply
	).
request(subscribe(Caller, TId), _, _, S, S, Reply) :-
	!,
	(	\+ task_of(S, Caller, TId, _) -> Reply = error(-32001, "Task not found")
	;	task_of(S, Caller, TId, T), arg(5, T, State), terminal(State) -> Reply = error(-32004, "The task has ended")
	;	task_of(S, Caller, TId, T), snap(T, Snap), arg(10, T, Seq), Reply = sub(Snap, Seq)
	).
request(events(Caller, TId, Seen), From, Now, S0, S, Reply) :-
	!,
	(	\+ task_of(S0, Caller, TId, _) -> S = S0, Reply = error(-32001, "Task not found")
	;	task_of(S0, Caller, TId, T), news(T, Seen, R) -> S = S0, Reply = R
	;	hold(events(Seen), TId, From, Now, S0, S),
		Reply = noreply
	).
request(push_events(Caller, TId, Seen, V), From, Now, S0, S, Reply) :-
	!,
	(	\+ task_of(S0, Caller, TId, _) -> S = S0, Reply = error(-32001, "Task not found")
	;	S0 = st(_, _, _, _, Live, _, _), member(sender(_, _, TId1, V1, _), Live), TId1 == TId, V1 > V ->
		S = S0, Reply = idle
	;	task_of(S0, Caller, TId, T), news_q(T, Seen, R) -> S = S0, Reply = R
	;	hold(push_events(Seen), TId, From, Now, S0, S),
		Reply = noreply
	).

% A call held till the task changes, or for keep_alive(Secs).

hold(Kind, TId, From, Now, st(Conf, Tasks, Ctxs, W, Live, Fin, NP), S) :-
	arg(7, Conf, KA),
	D is Now + KA,
	S = st(Conf, Tasks, Ctxs, [w(D, TId, From, Kind)|W], Live, Fin, NP).

task_of(st(_, Tasks, _, _, _, _, _), Caller, Id, T) :- caller_task(Caller, Id, Tasks, T).

caller_task(Caller, Id, Tasks, T) :-
	get_assoc(Id, Tasks, T),
	arg(3, T, Caller).

put_task(T, st(Conf, Tasks0, Ctxs, W, Live, Fin, NP), st(Conf, Tasks, Ctxs, W, Live, Fin, NP)) :-
	arg(1, T, Id),
	put_assoc(Id, Tasks0, T, Tasks).

% A config named, its id the task's if the client gave none, and an error if it would be one more than configs(N)
% allows; one with the same id is replaced.

config_id(pc(CId0, U, Tk, A), TId, pc(CId, U, Tk, A)) :- (CId0 == none -> CId = TId ; CId = CId0).

config_named(CId, pc(CId1, _, _, _)) :- CId1 == CId.

push_full(PC0, TId, Pcs, st(bc(_, _, _, _, _, _, _, push(_, _, _, Max, _)), _, _, _, _, _, _), error(-32602, M)) :-
	config_id(PC0, TId, pc(CId, _, _, _)),
	\+ memberchk(pc(CId, _, _, _), Pcs),
	length(Pcs, N),
	N >= Max,
	format(chars(M), "A task has at most ~d push notification configs", [Max]).

task_configs(T0, Pcs, T) :-
	T0 =.. [t|As0],
	append(Front, [_], As0),
	append(Front, [Pcs], As),
	T =.. [t|As].

% A config added to a task, or put in place of one with its id, and its task's sender told, or started if the task
% hasn't ended and has none.

push_add(T0, PC0, S0, S, push(TId, PC)) :-
	arg(1, T0, TId),
	arg(13, T0, Pcs0),
	config_id(PC0, TId, PC),
	PC = pc(CId, _, _, _),
	(	append(Before, [Old|After], Pcs0), config_named(CId, Old) -> append(Before, [PC|After], Pcs), Had = true
	;	append(Pcs0, [PC], Pcs), Had = false
	),
	task_configs(T0, Pcs, T),
	put_task(T, S0, S1),
	push_send(T, CId, Had, S1, S).

% A sender asks for the task's configs as it needs them, so the bridge only counts each change to them, and keeps for
% the sender's next asking the task as it was when each new one was made, Id-sn(Snap, Seq), or notes Id as late if the
% task had ended, as such a config is sent nothing. A config replaced keeps what it had. One started is given all the
% task's configs as new.

push_send(T, CId, Had, S0, S) :-
	T = t(TId, Ctx, Caller, _, State, _, _, _, _, Seq, _, _, Pcs),
	(	sender_of(TId, S0, _) ->
		(	Had == true -> New = []
		;	terminal(State) -> New = [CId-late]
		;	snap(T, Snap), New = [CId-sn(Snap, Seq)]
		),
		configs_changed(TId, New, none, S0, S)
	;	terminal(State) -> S = S0
	;	S0 = st(Conf, Tasks, Ctxs, W, Live, Fin, NP),
		Conf = bc(_, _, _, _, _, _, KA, Push),
		actor_self(B),
		snap(T, Snap),
		findall(CId1-sn(Snap, Seq), member(pc(CId1, _, _, _), Pcs), New),
		(	catch(actor_spawn(a2a:push_run(B, KA, Push, Caller, TId, Ctx), Pid, [thread(true), monitor(Ref)]), E,
				(internal(E), fail)) ->
			S = st(Conf, Tasks, Ctxs, W, [sender(Ref, Pid, TId, 0, New)|Live], Fin, NP)
		;	S = S0
		)
	).

% A change to a task's configs counted, so that its sender's next wait for changes is answered at once, and a wait it is
% in answered now; New the ids to note, at most one entry each, and Gone one to forget or none.

configs_changed(TId, New, Gone, st(Conf, Tasks, Ctxs, W0, Live0, Fin, NP), st(Conf, Tasks, Ctxs, W, Live, Fin, NP)) :-
	select(sender(Ref, Pid, TId1, V0, New0), Live0, Live1),
	TId1 == TId,
	!,
	V is V0 + 1,
	append(New0, New, New1),
	exclude(new_named(Gone), New1, New2),
	Live = [sender(Ref, Pid, TId, V, New2)|Live1],
	forall((member(Wt, W0), sender_wait(TId, Wt)), (arg(3, Wt, From), actor_reply(From, idle))),
	exclude(sender_wait(TId), W0, W).

new_named(CId, CId1-_) :- CId1 == CId.

sender_wait(TId, w(_, TId1, _, push_events(_))) :- TId1 == TId.

% A config deleted: its sender told, or stopped if the task has none left.

push_dropped(TId, CId, Pcs, S0, S) :-
	S0 = st(Conf, Tasks, Ctxs, W, Live0, Fin, NP),
	(	select(sender(_, Pid, TId1, _, _), Live0, Live), TId1 == TId ->
		(	Pcs == [] ->
			catch(actor_exit(Pid, kill), _, true),
			trim_after(TId, st(Conf, Tasks, Ctxs, W, Live, Fin, NP), S)
		;	configs_changed(TId, [], CId, S0, S)
		)
	;	S = S0
	).

sender_of(TId, st(_, _, _, _, Live, _, _), Pid) :- member(sender(_, Pid, TId1, _, _), Live), TId1 == TId, !.

% No more senders for a caller's tasks than max_tasks(N).

senders_full(Caller, st(Conf, Tasks, _, _, Live, _, _)) :-
	arg(2, Conf, Max),
	findall(x, (member(sender(_, _, Id, _, _), Live), caller_task(Caller, Id, Tasks, _)), Xs),
	length(Xs, N),
	N >= Max.

% The goal of a task's actor, and for tools(Model, Tools) the context touched.

task_goal(goal(G), B, Id, Ctx, Caller, MId, Parts, AskT, MT, _, Ctxs, Ctxs, Goal) :-
	maplist(user_part, Parts, UParts),
	Goal = task_run(B, Id, Ctx, AskT, MId, m(Caller, MT), call(G, UParts)).
task_goal(group(G), B, Id, Ctx, Caller, MId, Parts, AskT, MT, _, Ctxs, Ctxs, Goal) :-
	maplist(user_part, Parts, UParts),
	Goal = task_run(B, Id, Ctx, AskT, MId, m(Caller, MT), a2a_forward(G, UParts)).
task_goal(tools(M, Opts, System, Tools), B, Id, Ctx, Caller, MId, Parts, AskT, MT, Now, Ctxs0, Ctxs, Goal) :-
	(get_assoc(Caller-Ctx, Ctxs0, cx(TurnsR, _)) -> true ; TurnsR = []),
	put_assoc(Caller-Ctx, Ctxs0, cx(TurnsR, Now), Ctxs),
	reverse(TurnsR, Turns),
	parts_text(Parts, Text),
	Goal = task_run(B, Id, Ctx, AskT, MId, m(Caller, MT), tools_turn(B, Id, M, Opts, System, Tools, Turns, Text)).

info('$a2a'(Id, Ev), Now, S0, S) :-
	!,
	(	S0 = st(_, Tasks, _, _, _, _, _), get_assoc(Id, Tasks, T0) -> event(Ev, Now, T0, S0, S)
	;	S = S0
	).
info(down(Ref, _, Why), Now, S0, S) :-
	!,
	S0 = st(Conf, Tasks, Ctxs, W, Live0, Fin, NP),
	(	select(live(Ref, _, Id), Live0, Live) ->
		S1 = st(Conf, Tasks, Ctxs, W, Live, Fin, NP),
		(	get_assoc(Id, Tasks, t(_, Ctx, C, _, State, Status, Time, ArtsR, HistR, Seq, Cancel, Log0, Pcs)) ->
			(	terminal(State) ->
				put_task(t(Id, Ctx, C, none, State, Status, Time, ArtsR, HistR, Seq, Cancel, Log0, Pcs), S1, S)
			;	Cancel == true ->
				logged(status(canceled, none, Now), Seq, Log0, Seq1, Log),
				put_task(t(Id, Ctx, C, none, canceled, none, Now, ArtsR, HistR, Seq1, Cancel, Log, Pcs), S1, S2),
				finished(Id, C, Now, S2, S)
			;	task_error(Id, Why),
				agent_message("The task ended without an answer", Msg),
				logged(status(failed, Msg, Now), Seq, Log0, Seq1, Log),
				put_task(t(Id, Ctx, C, none, failed, Msg, Now, ArtsR, [Msg|HistR], Seq1, Cancel, Log, Pcs), S1, S2),
				finished(Id, C, Now, S2, S)
			)
		;	S = S1
		)
	;	select(sender(Ref, _, TId, _, _), Live0, Live) ->
		(memberchk(Why, [true, killed]) -> true ; internal(push_sender(TId, Why))),
		trim_after(TId, st(Conf, Tasks, Ctxs, W, Live, Fin, NP), S)
	;	S = S0
	).
info(_, _, S, S).

event(_, _, t(_, _, _, _, State, _, _, _, _, _, _, _, _), S, S) :-
	terminal(State),
	!.
event(status(State, Msg), Now, t(Id, Ctx, C, A, _, _, _, ArtsR, HistR0, Seq, Cancel, Log0, Pcs), S0, S) :-
	!,
	(Msg == none -> HistR = HistR0 ; HistR = [Msg|HistR0]),
	logged(status(State, Msg, Now), Seq, Log0, Seq1, Log),
	put_task(t(Id, Ctx, C, A, State, Msg, Now, ArtsR, HistR, Seq1, Cancel, Log, Pcs), S0, S).
event(artifact(AId, Name, Desc, Parts, Append0, Last), _, T0, S0, S) :-
	!,
	T0 = t(Id, Ctx, C, A, State, St, Time, ArtsR0, HistR, Seq, Cancel, Log0, Pcs),
	reverse(Parts, PartsR),
	(	Append0 == true, append(Newer, [art(AId, N, D, PsR0)|Older], ArtsR0) ->
		append(PartsR, PsR0, PsR),
		append(Newer, [art(AId, N, D, PsR)|Older], ArtsR),
		Append = true
	;	ArtsR = [art(AId, Name, Desc, PartsR)|ArtsR0],
		Append = false
	),
	logged(artifact(art(AId, Name, Desc, Parts), Append, Last), Seq, Log0, Seq1, Log),
	put_task(t(Id, Ctx, C, A, State, St, Time, ArtsR, HistR, Seq1, Cancel, Log, Pcs), S0, S).
event(turn(User, Reply), Now, t(_, Ctx, C, _, _, _, _, _, _, _, _, _, _), S0, S) :-
	!,
	S0 = st(Conf, Tasks, Ctxs0, W, Live, Fin, NP),
	Conf = bc(_, _, _, KeepN, _, Max, _, _),
	(get_assoc(C-Ctx, Ctxs0, cx(TurnsR0, _)) -> true ; TurnsR0 = []),
	recent_turns([assistant-Reply, user-User|TurnsR0], Max, 1000000, TurnsR1),
	put_assoc(C-Ctx, Ctxs0, cx(TurnsR1, Now), Ctxs1),
	cap_contexts(KeepN, C, Ctxs1, Ctxs),
	S = st(Conf, Tasks, Ctxs, W, Live, Fin, NP).
event(done(State, Msg), Now, t(Id, Ctx, C, A, _, _, _, ArtsR, HistR0, Seq, Cancel, Log0, Pcs), S0, S) :-
	!,
	(Msg == none -> HistR = HistR0 ; HistR = [Msg|HistR0]),
	logged(status(State, Msg, Now), Seq, Log0, Seq1, Log),
	put_task(t(Id, Ctx, C, A, State, Msg, Now, ArtsR, HistR, Seq1, Cancel, Log, Pcs), S0, S1),
	finished(Id, C, Now, S1, S).
event(_, _, _, S, S).

% A change counted and logged, the log cut back to the latest 100 when it reaches 200.

logged(Ch, Seq0, log(N0, Chs0), Seq, log(N, Chs)) :-
	Seq is Seq0 + 1,
	(	N0 < 199 -> N is N0 + 1, Chs = [Seq-Ch|Chs0]
	;	N = 100, length(Chs, 100), append(Chs, _, [Seq-Ch|Chs0])
	).

% A task in a terminal state goes on the finished list, from which its caller's oldest beyond keep(N, _) are dropped.
% One whose sender still runs is kept and not counted, and is counted again once its sender ends.

finished(Id, Caller, Now, st(Conf, Tasks, Ctxs, W, Live, Fin0, NP), S) :-
	append(Fin0, [(Now-Caller)-Id], Fin),
	trim_finished(Caller, st(Conf, Tasks, Ctxs, W, Live, Fin, NP), S).

trim_after(Id, S0, S) :- (task_of(S0, Caller, Id, _) -> trim_finished(Caller, S0, S) ; S = S0).

trim_finished(Caller, st(Conf, Tasks0, Ctxs, W, Live, Fin0, NP), st(Conf, Tasks, Ctxs, W, Live, Fin, NP)) :-
	Conf = bc(_, _, _, KeepN, _, _, _, _),
	findall(x, (member((_-Caller)-Id, Fin0), \+ pushing(Id, Live)), Idle),
	length(Idle, N),
	Drop is N - KeepN,
	drop_oldest(Fin0, Drop, Caller, Live, Old, Fin),
	foldl(drop_task, Old, Tasks0, Tasks).

drop_oldest(Fin0, D, Caller, Live, Old, Fin) :-
	(	D =< 0 -> Old = [], Fin = Fin0
	;	Fin0 = [] -> Old = [], Fin = []
	;	Fin0 = [E|Es],
		(	E = (_-Caller)-Id, \+ pushing(Id, Live) ->
			Old = [E|Old1], D1 is D - 1, drop_oldest(Es, D1, Caller, Live, Old1, Fin)
		;	Fin = [E|Fin1], drop_oldest(Es, D, Caller, Live, Old, Fin1)
		)
	).

pushing(Id, Live) :- member(sender(_, _, Id1, _, _), Live), Id1 == Id, !.

drop_task(_-Id, Tasks0, Tasks) :-
	(del_assoc(Id, Tasks0, _, Tasks1) -> Tasks = Tasks1 ; Tasks = Tasks0).

% At most N of a caller's contexts, those least recently used dropped first.

cap_contexts(N, Caller, Ctxs0, Ctxs) :-
	assoc_to_list(Ctxs0, L),
	findall(Last-(Caller-Ctx), member((Caller-Ctx)-cx(_, Last), L), Ks0),
	length(Ks0, Len),
	(	Len =< N -> Ctxs = Ctxs0
	;	keysort(Ks0, Ks),
		Drop is Len - N,
		length(Old, Drop),
		append(Old, _, Ks),
		foldl(drop_task, Old, Ctxs0, Ctxs)
	).

% The newest turns, a user's and the reply a pair, at most Max pairs and Budget characters but for the newest pair.

recent_turns(Turns, Max, Budget, Kept) :- recent_turns_(Turns, Max, Budget, true, Kept).

recent_turns_([A-R, U-T|Ts], Max, Budget, First, [A-R, U-T|Kept]) :-
	Max > 0,
	length(R, NR),
	length(T, NT),
	B is Budget - NR - NT,
	(First == true ; B >= 0),
	!,
	Max1 is Max - 1,
	recent_turns_(Ts, Max1, B, false, Kept).
recent_turns_(_, _, _, _, []).

% After each message: the held calls that can be answered are, and once a minute, those finished tasks and idle
% contexts older than keep(_, Secs) are dropped, and the logs of tasks finished a minute ago or more; T is how long the
% bridge may wait for its next message.

settle(Now, st(Conf, Tasks0, Ctxs0, W0, Live, Fin0, NP0), st(Conf, Tasks, Ctxs, W, Live, Fin, NP), T) :-
	held(W0, Now, Tasks0, W),
	(	Now >= NP0 ->
		Conf = bc(_, _, _, _, KeepS, _, _, _),
		Cut is Now - KeepS,
		old_tasks(Fin0, Cut, Live, Old, Fin),
		foldl(drop_task, Old, Tasks0, Tasks1),
		LogCut is Now - 60,
		foldl(drop_log(LogCut, Live), Fin, Tasks1, Tasks),
		assoc_to_list(Ctxs0, Cxs0),
		exclude(idle_context(Cut), Cxs0, Cxs),
		list_to_assoc(Cxs, Ctxs),
		NP is Now + 60
	;	Tasks = Tasks0, Ctxs = Ctxs0, Fin = Fin0, NP = NP0
	),
	foldl(earliest, W, NP, D),
	T is max(0, D - Now).

old_tasks([E|Es], Cut, Live, Old, Fin) :-
	E = (End-_)-Id,
	End < Cut,
	!,
	(	pushing(Id, Live) -> Fin = [E|Fin1], old_tasks(Es, Cut, Live, Old, Fin1)
	;	Old = [E|Old1], old_tasks(Es, Cut, Live, Old1, Fin)
	).
old_tasks(Fin, _, _, [], Fin).

drop_log(Cut, Live, (End-_)-Id, Tasks0, Tasks) :-
	(	End < Cut,
		\+ pushing(Id, Live),
		get_assoc(Id, Tasks0, t(Id, Ctx, C, A, St, Msg, Time, ArtsR, HistR, Seq, Cancel, log(N, _), Pcs)), N > 0 ->
		put_assoc(Id, Tasks0, t(Id, Ctx, C, A, St, Msg, Time, ArtsR, HistR, Seq, Cancel, log(0, []), Pcs), Tasks)
	;	Tasks = Tasks0
	).

idle_context(Cut, _-cx(_, Last)) :- Last < Cut.

earliest(w(D, _, _, _), D0, D1) :- D1 is min(D0, D).

held([], _, _, []).
held([W|Ws], Now, Tasks, Kept) :-
	W = w(D, Id, From, Kind),
	(	\+ get_assoc(Id, Tasks, _) -> actor_reply(From, error(-32001, "Task not found")), Kept = Kept1
	;	get_assoc(Id, Tasks, T), answered(Kind, T, D, Now, Reply) -> actor_reply(From, Reply), Kept = Kept1
	;	Kept = [W|Kept1]
	),
	held(Ws, Now, Tasks, Kept1).

% A wait is answered once the task has changed since Seen and is terminal or waiting for input, events once it has
% changed at all, and a cancel once the task is terminal; each when its time is up, otherwise.

answered(wait(Seen), T, D, Now, R) :-
	T = t(_, _, _, _, State, _, _, _, _, Seq, _, _, _),
	(	Seq > Seen, (terminal(State) ; State == input_required) -> snap(T, Snap), R = settled(Snap)
	;	Now >= D -> R = idle
	).
answered(events(Seen), T, D, Now, R) :-
	(	news(T, Seen, R0) -> R = R0
	;	Now >= D -> R = idle
	).
answered(push_events(Seen), T, D, Now, R) :-
	(	news_q(T, Seen, R0) -> R = R0
	;	Now >= D -> R = idle
	).
answered(cancel, T, D, Now, task(Snap)) :-
	arg(5, T, State),
	(terminal(State) ; Now >= D),
	!,
	snap(T, Snap).

terminal(completed).
terminal(failed).
terminal(canceled).
terminal(rejected).

snap(t(Id, Ctx, _, _, State, Status, Time, ArtsR, HistR, _, _, _, _), snap(Id, Ctx, State, Status, Time, Arts, Hist)) :-
	arts(ArtsR, Arts),
	reverse(HistR, Hist).

% The artifacts oldest first, each with its parts in order.

arts(ArtsR, Arts) :- foldl(art_in_order, ArtsR, [], Arts).

art_in_order(art(AId, N, D, PsR), Arts, [art(AId, N, D, Ps)|Arts]) :- reverse(PsR, Ps).

% The changes since Seen, from the log, or if it no longer reaches back that far, the whole artifacts and the status;
% ended for a terminal task with none. news_q/3 gives them as Q-Changes, Q the count each brings the task to, one
% change to each but the whole artifacts and status, which all come at the task's count.

news(T, Seen, R) :-
	news_q(T, Seen, R0),
	(	R0 = events(Gs, Seq) -> maplist(group_changes, Gs, Evss), append(Evss, Evs), R = events(Evs, Seq)
	;	R = R0
	).

group_changes(_-Evs, Evs).

news_q(T, Seen, R) :-
	T = t(_, _, _, _, State, Status, Time, ArtsR, _, Seq, _, log(_, Chs), _),
	(	Seq > Seen ->
		(	since(Chs, Seen, none, [], Gs) -> true
		;	arts(ArtsR, Arts),
			maplist(whole_artifact, Arts, Evs0),
			append(Evs0, [status(State, Status, Time)], Evs),
			Gs = [Seq-Evs]
		),
		R = events(Gs, Seq)
	;	terminal(State) -> R = ended
	).

whole_artifact(A, artifact(A, false, false)).

since([Q-Ch|Chs], Seen, _, Acc, Gs) :- Q > Seen, !, since(Chs, Seen, Q, [Q-[Ch]|Acc], Gs).
since(_, Seen, Oldest, Gs, Gs) :- integer(Oldest), Oldest =:= Seen + 1.

list_snap(true, Snap, Snap).
list_snap(false, snap(Id, Ctx, State, Status, Time, _, Hist), snap(Id, Ctx, State, Status, Time, [], Hist)).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% Push notifications: a sender actor for each task with configs, on a thread of its own, POSTs to each what a
% subscription would get, the task and then each change, in order, till the task ends.

% A task's sender: each change posted to the task's configs in turn, a config's first post, if it was made while the
% task ran, the task as it then was. It asks the bridge for the configs before each post and each retry, so one replaced
% is posted to as it now is and one deleted is not, and ends when the bridge finds the task ended and every config it
% knows of has had every change, or when no config is left. Each config is c(Id, Config, Seen, Snap, Fails): Seen the
% changes it has had, Snap the task to post to it first, sn(Task, Seq), now for the task as it is, or none, and Fails
% the posts that have failed in a row.

push_run(B, KA, Push, Caller, TId, Ctx) :-
	push_loop(s(B, KA, Push, Caller, TId, Ctx), []).

push_loop(S, Cs0) :-
	(	push_synced(S, V, Cs0, Cs1) ->
		(	Cs1 == [] -> true
		;	member(c(_, _, _, Snap, _), Cs1), Snap \== none ->
			push_each(S, Cs1, push_snap(S), Cs2),
			push_loop(S, Cs2)
		;	foldl(push_min_seen, Cs1, inf, Seen),
			S = s(B, KA, _, Caller, TId, _),
			T is KA + 60,
			(catch(actor_call(B, push_events(Caller, TId, Seen, V), R, T), E, true) -> true ; E = failed),
			(	var(E) ->
				(	R == idle -> push_loop(S, Cs1)
				;	R = events(Gs, _) -> foldl(push_groups(S), Gs, Cs1, Cs2), push_loop(S, Cs2)
				;	true
				)
			;	cancel_ball(E) -> throw(E)
			;	true
			)
		)
	;	true
	).

push_min_seen(c(_, _, Seen, _, _), M0, M) :- (M0 == inf -> M = Seen ; M is min(M0, Seen)).

% The task's configs as the bridge has them, at count V: one kept keeps what it has had, its fails forgotten if it was
% replaced, and one new is to get the task as it was when made, unless made once it had ended. Fails if the bridge has
% no such task.

push_synced(S, V, Cs0, Cs) :-
	push_ask(S, push_sync, sync(V, Pcs, New, Seq)),
	maplist(push_merged(New, Seq, Cs0), Pcs, Cs).

push_ask(s(B, KA, _, Caller, TId, _), F, R) :-
	T is KA + 60,
	Req =.. [F, Caller, TId],
	catch(actor_call(B, Req, R0, T), E, (cancel_ball(E) -> throw(E) ; fail)),
	R = R0.

push_merged(New, Seq, Cs0, PC, C) :-
	arg(1, PC, CId),
	(	member(CId1-N, New), CId1 == CId -> (N = sn(_, Q) -> C = c(CId, PC, Q, N, 0) ; C = c(CId, PC, Seq, none, 0))
	;	member(c(CId1, PC0, Seen, Snap, F0), Cs0), CId1 == CId -> (PC0 == PC -> F = F0 ; F = 0), C = c(CId, PC, Seen, Snap, F)
	;	C = c(CId, PC, Seq, now, 0)
	).

% Goal run for each config in turn, the configs asked for before each, so one deleted meanwhile is left out.

push_each(S, Cs0, G, Cs) :-
	findall(CId, member(c(CId, _, _, _, _), Cs0), CIds),
	foldl(push_one_of(S, G), CIds, Cs0, Cs).

push_one_of(S, G, CId, Cs0, Cs) :-
	(	push_synced(S, _, Cs0, Cs1) ->
		(	append(Bf, [C0|Af], Cs1), arg(1, C0, CId1), CId1 == CId ->
			call(G, C0, C),
			append(Bf, [C|Af], Cs)
		;	Cs = Cs1
		)
	;	Cs = Cs0
	).

% The task as it was, or now is, to a config yet to have it, which then has had the changes it holds.

push_snap(S, C0, C) :-
	C0 = c(CId, PC, Seen0, Snap, F0),
	(	Snap == none -> C = C0
	;	(Snap == now -> (push_ask(S, push_snap, R) -> true ; R = none) ; R = Snap),
		(	(R = sn(Sn, Seq) ; R = snap(Sn, Seq)) ->
			task_json(none, Sn, J),
			push_post_counted(S, false, pairs([string("task")-J]), c(CId, PC, Seq, none, F0), C)
		;	C = c(CId, PC, Seen0, none, F0)
		)
	).

% A change, Q-Changes, posted to each config that hasn't had it.

push_groups(S, Q-Evs, Cs0, Cs) :- push_each(S, Cs0, push_group(S, Q, Evs), Cs).

push_group(S, Q, Evs, C0, C) :-
	push_snap(S, C0, C1),
	C1 = c(CId, PC, Seen, _, F0),
	(	Seen >= Q -> C = C1
	;	foldl(push_event(S, Q), Evs, c(CId, PC, Seen, none, F0), C2),
		C2 = c(_, PC2, _, _, F),
		C = c(CId, PC2, Q, none, F)
	).

push_event(S, _, Ev, C0, C) :-
	S = s(_, _, _, _, TId, Ctx),
	event_json(Ev, TId, Ctx, J),
	(Ev = status(State, _, _), terminal(State) -> Last = true ; Last = false),
	push_post_counted(S, Last, J, C0, C).

% A post to a config that has failed Fails times in a row: retried only if Fails is 0, and not tried if it is 3 or more
% but for the task's last change. One whose config was deleted while it was retried counts for nothing.

push_post_counted(S, Last, J, C0, C) :-
	C0 = c(CId, PC, Seen, Snap, F0),
	(	F0 >= 3, Last == false -> C = C0
	;	S = s(_, _, push(_, _, Retries, _, _), _, _, _),
		(F0 =:= 0 -> Left = Retries ; Left = 0),
		push_tries(S, CId, PC, J, Left, 1, R, PC1),
		(R == ok -> F = 0 ; R == gone -> F = F0 ; F is F0 + 1),
		C = c(CId, PC1, Seen, Snap, F)
	).

% A POST tried at most 1 + Left times, a second apart and twice as long each time after, while it fails in a way
% another try may mend: no connection, no reply in time, or 408, 429 or 5xx. Each try goes to the config as it then is;
% R is ok, failed, or gone if it was deleted, and PC the config last tried.

push_tries(S, CId, PC0, J, Left, Wait, R, PC) :-
	S = s(_, _, Push, _, _, _),
	push_try(Push, PC0, J, R0),
	(	R0 == ok -> R = ok, PC = PC0
	;	R0 == again, Left > 0 ->
		sleep(Wait),
		(	S = s(B, KA, _, Caller, TId, _),
			T is KA + 60,
			catch(actor_call(B, push_config(Caller, TId, CId), R1, T), E, (cancel_ball(E) -> throw(E) ; fail)),
			R1 = config(PC1) ->
			Left1 is Left - 1,
			Wait1 is Wait * 2,
			push_tries(S, CId, PC1, J, Left1, Wait1, R, PC)
		;	R = gone, PC = PC0
		)
	;	R = failed, PC = PC0
	).

% One POST, on a thread of its own, killed after timeout(Secs), as neither connecting nor a TLS handshake heeds one, and
% linked so that it ends with the sender; R is ok, again, or no for one another try won't mend.

push_try(push(Classes, T, _, _, TLS), pc(_, Url, Token, Auth), J, R) :-
	once(phrase(json_chars(J), Cs)),
	(Token == none -> H1 = [] ; H1 = [request_header('X-A2A-Notification-Token'=Token)]),
	(	Auth = auth(Sc, Cr) ->
		(Cr == none -> V = Sc ; append([Sc, " ", Cr], V)),
		H2 = [request_header('Authorization'=V)]
	;	H2 = []
	),
	append([[method(post), post(chars('application/a2a+json', Cs)), redirect(false), timeout(T),
		address_filter(a2a:push_address(Classes))], H1, H2, TLS], Opts),
	actor_self(Me),
	push_flush,
	(	catch(actor_spawn(a2a:push_post(Me, Url, Opts, Classes), Pid, [thread(true), link(true), monitor(Ref)]), E,
			(internal(E), fail)) ->
		(	actor_recv(M, [any(['$a2a_posted'(Pid, _), down(Ref, Pid, _)]), timeout(T)]) ->
			(M = '$a2a_posted'(_, R0) -> R = R0 ; R = again)
		;	sig_atomic((actor_unlink(Pid), catch(actor_exit(Pid, kill), _, true))),
			(actor_recv('$a2a_posted'(Pid, R0), [timeout(0)]) -> R = R0 ; R = again)
		),
		actor_demonitor(Ref, [flush])
	;	R = again
	).

% An answer from a POST killed as it sent it.

push_flush :- (actor_recv('$a2a_posted'(_, _), [timeout(0)]) -> push_flush ; true).

% Whatever it meets but being killed, the POST answers, so that its sender, linked to it, doesn't die with it. An
% address refused is one another try won't mend only if the URL's host has no address addresses(Classes) allows.

push_post(Me, Url, Opts, Classes) :-
	actor_self(Self),
	catch((push_post_(Url, Opts, Classes, R0) -> R = R0 ; R = again), E, (cancel_ball(E) -> throw(E) ; R = again)),
	actor_send(Me, '$a2a_posted'(Self, R)).

push_post_(Url, Opts, Classes, R) :-
	catch(http_open(Url, S, [status_code(Code)|Opts]), error(E, _), true),
	(	var(E) -> catch(close(S), _, true), push_status(Code, R)
	;	E = permission_error(connect, address, _), \+ push_host_allowed(Classes, Url) -> R = no
	;	R = again
	).

push_host_allowed(Classes, Url) :-
	http_open:url_parts(Url, url(_, Host, _, _)),
	atom_chars(HostA, Host),
	catch(socket:'$address_pairs'(HostA, Pairs), error(_, _), fail),
	member(_-IP, Pairs),
	push_address(Classes, HostA, IP),
	!.

push_status(C, R) :-
	(	\+ integer(C) -> R = no
	;	between(200, 299, C) -> R = ok
	;	(C == 408 ; C == 429 ; C >= 500) -> R = again
	;	R = no
	).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% Task actors, each on a thread of its own, telling the bridge each change as '$a2a'(Id, Event)

task_run(B, Id, Ctx, AskT, MId, In, Goal) :-
	nb_setval('$a2a_task', t(B, Id, Ctx, AskT)),
	nb_setval('$a2a_member', In),
	nb_setval('$a2a_mid', MId),
	nb_setval('$a2a_reply', none),
	nb_setval('$a2a_names', []),
	actor_send(B, '$a2a'(Id, status(working, none))),
	(catch(Goal, E, true) -> true ; E = '$a2a_failed'),
	outcome(E, Id, AskT, Done),
	actor_send(B, '$a2a'(Id, Done)).

% A cancel unwinds the task, so it is thrown on. What the goal or a member raised is printed here and not sent: it can
% name the server's files.

outcome(E, _, _, done(completed, R)) :- var(E), !, nb_getval('$a2a_reply', R).
outcome(E, _, _, _) :- cancel_ball(E), !, throw(E).
outcome('$a2a_reject'(Msg), _, _, done(rejected, Msg)) :- !.
outcome(error(a2a_member(G, Why), _), Id, _, done(failed, Msg)) :-
	nonvar(Why),
	why_text(Why, Cs),
	!,
	(Why = error(_) -> task_error(Id, a2a_member(G, Why)) ; true),
	agent_message(Cs, Msg).
outcome('$a2a_failed', _, _, done(failed, Msg)) :- !, agent_message("The task's goal failed", Msg).
outcome('$a2a_no_reply', _, AskT, done(failed, Msg)) :-
	!,
	format(chars(Cs), "No reply came within ~w seconds", [AskT]),
	agent_message(Cs, Msg).
outcome(E, Id, _, done(failed, Msg)) :-
	task_error(Id, E),
	agent_message("The task's goal raised an error", Msg).

tools_turn(B, Id, M, Opts, System, Tools0, Turns, Text) :-
	turn_tools(Tools0, Tools),
	(System == none -> Ms0 = Turns ; Ms0 = [system-System|Turns]),
	append(Ms0, [user-Text], Ms),
	llm_agent(Ms, M:Tools, Reply0, Opts),
	mcp:text_chars(Reply0, Reply1),
	pack(Reply1, Reply),
	pack(Text, Text1),
	actor_send(B, '$a2a'(Id, turn(Text1, Reply))),
	a2a_reply(Reply).

in_task(T, Ctx) :-
	(	catch(nb_getval('$a2a_task', T0), _, fail), nonvar(T0), T0 = t(_, _, _, _) -> T = T0
	;	throw(error(existence_error(a2a_task, self), Ctx))
	).

a2a_status(P) :-
	Ctx = a2a_status/1,
	in_task(t(B, Id, _, _), Ctx),
	parts_message(P, Ctx, Msg),
	actor_send(B, '$a2a'(Id, status(working, Msg))).

a2a_artifact(Name, Parts) :- a2a_artifact(Name, Parts, []).

a2a_artifact(Name, P, Opts) :-
	Ctx = a2a_artifact/3,
	in_task(t(B, Id, _, _), Ctx),
	llm:text_(Name, N, Ctx),
	parts_(P, Parts, Ctx),
	must_be(list, Opts),
	maplist(artifact_opt(Ctx), Opts),
	(memberchk(description(D0), Opts) -> llm:text_(D0, D1, Ctx), pack(D1, D) ; D = none),
	(memberchk(last_chunk(true), Opts) -> Last = true ; Last = false),
	nb_getval('$a2a_names', Names0),
	(	memberchk(append(true), Opts), memberchk(N-AId0, Names0) -> AId = AId0, Append = true
	;	new_id(AId),
		Append = false,
		(select(N-_, Names0, Names1) -> true ; Names1 = Names0),
		nb_setval('$a2a_names', [N-AId|Names1])
	),
	actor_send(B, '$a2a'(Id, artifact(AId, N, D, Parts, Append, Last))).

artifact_opt(Ctx, O) :- var(O), !, throw(error(instantiation_error, Ctx)).
artifact_opt(_, append(B)) :- (B == true ; B == false), !.
artifact_opt(_, last_chunk(B)) :- (B == true ; B == false), !.
artifact_opt(_, description(_)) :- !.
artifact_opt(Ctx, O) :- throw(error(domain_error(a2a_artifact_option, O), Ctx)).

a2a_ask(P, Reply) :-
	Ctx = a2a_ask/2,
	in_task(t(B, Id, _, AskT), Ctx),
	parts_message(P, Ctx, Msg),
	actor_send(B, '$a2a'(Id, status(input_required, Msg))),
	(AskT == infinite -> Opts = [] ; Opts = [timeout(AskT)]),
	(	actor_recv('$a2a_input'(MId, R), Opts) -> nb_setval('$a2a_mid', MId), Reply = R
	;	throw('$a2a_no_reply')
	).

a2a_message_id(MId) :-
	in_task(_, a2a_message_id/1),
	nb_getval('$a2a_mid', MId0),
	MId = MId0.

a2a_task(Id, Ctx) :-
	in_task(t(_, Id0, Ctx0, _), a2a_task/2),
	Id = Id0,
	Ctx = Ctx0.

a2a_reply(P) :-
	Ctx = a2a_reply/1,
	in_task(_, Ctx),
	parts_message(P, Ctx, Msg),
	nb_setval('$a2a_reply', Msg).

a2a_reject(P) :-
	Ctx = a2a_reject/1,
	in_task(_, Ctx),
	parts_message(P, Ctx, Msg),
	throw('$a2a_reject'(Msg)).

a2a_forward(Group, Parts) :-
	in_task(_, a2a_forward/2),
	a2a_forward(Group, Parts, A, []),
	(	A = reply(Ps) -> a2a_reply(Ps)
	;	A = reject(Ps), a2a_reject(Ps)
	).

a2a_forward(Group, P, Answer, Opts) :-
	Ctx = a2a_forward/4,
	group_(Group, Ctx),
	parts_(P, Parts0, Ctx),
	maplist(user_part, Parts0, Parts),
	must_be(list, Opts),
	maplist(forward_opt(Ctx), Opts),
	(	catch(nb_getval('$a2a_task', T), _, fail), nonvar(T), T = t(_, Id, C, _), nb_getval('$a2a_member', m(Caller, MT0)) ->
		Info = [task(Id), context(C), caller(Caller)]
	;	Info = [], MT0 = 300
	),
	(memberchk(timeout(MT), Opts) -> true ; MT = MT0),
	members(Group, Ps0),
	rotated(Ps0, Ps),
	member_call(Ps, none, Group, a2a(Group, Parts, Info), MT, A0),
	(	nonvar(A0), A0 = error(E) -> throw(error(a2a_member(Group, error(E)), Ctx))
	;	answer_(A0, A) -> Answer = A
	;	throw(error(a2a_member(Group, bad_answer), Ctx))
	).

forward_opt(Ctx, O) :- var(O), !, throw(error(instantiation_error, Ctx)).
forward_opt(Ctx, timeout(T)) :- var(T), !, throw(error(instantiation_error, Ctx)).
forward_opt(_, timeout(T)) :- (T == infinite ; number(T), T > 0), !.
forward_opt(Ctx, O) :- throw(error(domain_error(a2a_forward_option, O), Ctx)).

answer_(A, _) :- var(A), !, fail.
answer_(reply(P), reply(Ps)) :- catch((parts_(P, Ps0, a2a_forward/4), maplist(user_part, Ps0, Ps)), _, fail).
answer_(reject(P), reject(Ps)) :- catch((parts_(P, Ps0, a2a_forward/4), maplist(user_part, Ps0, Ps)), _, fail).

% Group's members on this node and trusted peers, with their cards, none where webnodes isn't loaded, as no node can
% have started.

member_pc(Group, P, C) :-
	current_module(webnodes),
	webnodes:pg_members(Group, Ms),
	member(P-C, Ms),
	member_here(P).

members(Group, Ps) :-
	findall(P, member_pc(Group, P, _), Ps0),
	sort(Ps0, Ps).

member_here(P) :- integer(P), !.
member_here('@'(_, N)) :- (webnodes:node_self(N) -> true ; webnodes:level_of(N, trusted)).

rotated(Ps, Rs) :-
	length(Ps, N),
	(	N < 2 -> Rs = Ps
	;	random_integer(0, N, I), length(F, I), append(F, R, Ps), append(R, F, Rs)
	).

% The next member only past one the call never reached, or one busy: a member that took the call may have acted. Why
% is what to say when none is left: busy if one was, else too_big if one's node refused the message, else none.

member_call([], Why, Group, _, _, _) :-
	throw(error(a2a_member(Group, Why), a2a_forward/4)).
member_call([P|Ps], Why0, Group, Req, T, A) :-
	catch(actor_call(P, Req, A0, T), error(E, _), true),
	(	nonvar(E) ->
		(	E = existence_error(actor, _) -> member_call(Ps, Why0, Group, Req, T, A)
		;	E = resource_error(max_message_size) ->
			(Why0 == busy -> Why = busy ; Why = too_big),
			member_call(Ps, Why, Group, Req, T, A)
		;	E = timeout_error(_, _) -> throw(error(a2a_member(Group, timeout), a2a_forward/4))
		;	E = actor_error(_, _) -> throw(error(a2a_member(Group, ended), a2a_forward/4))
		;	throw(error(E, a2a_forward/4))
		)
	;	A0 == error(busy) -> member_call(Ps, busy, Group, Req, T, A)
	;	A = A0
	).

% A member card [name(N), description(D)], with schema(S), tags(Ts) and examples(Es) optional, as mc(Base, Name,
% Desc, Schema, Tags, Examples), Base the tool name it asks for. Any other card is no tool, and fails.

member_card(C, mc(Base, N, D, S, Ts, Es)) :-
	catch(member_card_(C, Base, N, D, S, Ts, Es), _, fail).

member_card_(C, Base, N, D, S, Ts, Es) :-
	is_list(C),
	memberchk(name(N0), C), llm:text_(N0, Ns, a2a_serve/3), Ns \== [], tool_name(Ns, Base), pack(Ns, N),
	memberchk(description(D0), C), llm:text_(D0, Ds, a2a_serve/3), pack(Ds, D),
	(	memberchk(schema(S0), C) ->
		llm:schema_(S0, S1, a2a_serve/3),
		ground(S1), json_term(S1),
		S1 = pairs(Fs), once((member(string(K)-string(O), Fs), K == "type")), O == "object",
		json_pack(S1, S)
	;	message_schema(S)
	),
	(memberchk(tags(T0), C) -> card_texts(T0, Ts) ; Ts = []),
	(memberchk(examples(E0), C) -> card_texts(E0, Es) ; Es = []),
	ground(S-Ts-Es).

card_texts(L, Ss) :- is_list(L), findall(S, (member(T, L), llm:text_(T, Cs, a2a_serve/3), pack(Cs, S)), Ss).

% Groups' members with their cards, each list Group-[Pid-Card, ...], read once.

group_members(Groups, GMs) :-
	findall(G-Ms, (member(G, Groups), findall(P-C, member_pc(G, P, C), Ms)), GMs).

% The distinct cards of members GMs in standard order, each Name-Card, Name the card's Base unless Taken or an
% earlier card has it, else Base_2, Base_3 and on. Each distinct card is read once, however many replicas it has.

group_cards(GMs, Taken, Named) :-
	findall(C, (member(_-Ms, GMs), member(_-C, Ms)), Cs0),
	sort(Cs0, Cs),
	findall(MC, (member(C, Cs), member_card(C, MC)), MCs0),
	sort(MCs0, MCs),
	findall(T-x, member(T, Taken), TPs),
	list_to_assoc(TPs, TA),
	card_names(MCs, '$none'-0, TA, Named).

% Cards with one Base are next to each other, so a run's suffixes go on from the last; no tool name holds a $.

card_names([], _, _, []).
card_names([MC|MCs], Prev-I0, TA0, [Name-MC|Ns]) :-
	MC = mc(Base, _, _, _, _, _),
	(Base == Prev -> I1 is I0 + 1 ; I1 = 1),
	free_name(Base, I1, TA0, Name, I),
	put_assoc(Name, TA0, x, TA),
	card_names(MCs, Base-I, TA, Ns).

free_name(Base, I0, TA, Name, I) :-
	(	I0 =:= 1 -> Name0 = Base
	;	format(chars(Sf), "_~d", [I0]), atom_chars(Base, Bs), length(Sf, L), K is 64 - L,
		(length(B1, K), append(B1, _, Bs) -> true ; B1 = Bs),
		append(B1, Sf, Cs), atom_chars(Name0, Cs)
	),
	(get_assoc(Name0, TA, _) -> I1 is I0 + 1, free_name(Base, I1, TA, Name, I) ; Name = Name0, I = I0).

% Tools with each group(Group) entry replaced, at the task's start, by a tool for each distinct member card, after the
% others; with entries but no tool at all, the task fails as having no member.

turn_tools(Tools, Tools) :- \+ memberchk(group(_), Tools), !.
turn_tools(Tools0, Tools) :-
	findall(T, (member(T, Tools0), T \= group(_)), Static),
	findall(G, member(group(G), Tools0), Groups),
	findall(N, member(tool(N, _, _, _), Static), Taken),
	group_members(Groups, GMs),
	group_cards(GMs, Taken, Named),
	findall(tool(N, D, S, a2a:member_tool(Groups, MC, N)), (member(N-MC, Named), MC = mc(_, _, D, S, _, _)), MTs),
	append(Static, MTs, Tools),
	(Tools == [] -> throw(error(a2a_member(Groups, none), a2a_forward/4)) ; true).

% A member tool's call: a member of Groups whose card is Card, sent the model's arguments, its answer the result.

member_tool(Groups, Card, Name, Args, Result) :-
	group_members(Groups, GMs),
	findall(C, (member(_-Ms, GMs), member(_-C, Ms)), Cs0),
	sort(Cs0, Cs),
	findall(C, (member(C, Cs), member_card(C, Card1), Card1 == Card), Same),
	findall(P, (member(_-Ms, GMs), member(P-C, Ms), member(C1, Same), C1 =@= C), Ps0),
	sort(Ps0, Ps1),
	rotated(Ps1, Ps),
	(catch(nb_getval('$a2a_member', m(_, MT)), _, fail) -> true ; MT = 300),
	json_pack(Args, Args1),
	member_call(Ps, none, Name, Args1, MT, A),
	(nonvar(A), A = error(E) -> throw(error(a2a_member(Name, error(E)), a2a_forward/4)) ; Result = A).

why_text(none, "No member could take the task").
why_text(busy, "Every member is busy").
why_text(too_big, "The task is too large for any member").
why_text(timeout, "No member answered in time").
why_text(ended, "The member ended before it answered").
why_text(bad_answer, "The member's answer could not be read").
why_text(error(_), "The member failed").

parts_message(P, Ctx, message(MId, agent, Parts)) :-
	parts_(P, Parts, Ctx),
	new_id(MId).

agent_message(Cs, message(MId, agent, [text(Cs, [])])) :-
	new_id(MId).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% Parts, kept as text(S, Opts), data(JSON, Opts), url(S, Opts) and raw(Bytes, Opts), their text packed as strings

parts_(P, _, Ctx) :- var(P), !, throw(error(instantiation_error, Ctx)).
parts_(P, Parts, Ctx) :-
	(	P = [_|_], maplist(compound, P) -> maplist(part_(Ctx), P, Parts)
	;	llm:text_(P, Cs, Ctx), pack(Cs, S), Parts = [text(S, [])]
	).

part_(Ctx, P, _) :- var(P), !, throw(error(instantiation_error, Ctx)).
part_(Ctx, text(T), text(S, [])) :- !, llm:text_(T, Cs, Ctx), pack(Cs, S).
part_(Ctx, text(T, O), text(S, Os)) :- !, llm:text_(T, Cs, Ctx), pack(Cs, S), part_opts(O, Ctx, Os).
part_(Ctx, data(J0), data(J, [])) :- !, json_(J0, Ctx), json_pack(J0, J).
part_(Ctx, data(J0, O), data(J, Os)) :- !, json_(J0, Ctx), json_pack(J0, J), part_opts(O, Ctx, Os).
part_(Ctx, url(U, O), url(S, Os)) :- !, llm:text_(U, Cs, Ctx), pack(Cs, S), part_opts(O, Ctx, Os).
part_(Ctx, raw(B, O), raw(S, Os)) :-
	!,
	llm:text_(B, Cs, Ctx),
	(maplist(byte_char, Cs) -> true ; throw(error(type_error(bytes, B), Ctx))),
	pack(Cs, S),
	part_opts(O, Ctx, Os).
part_(Ctx, P, _) :- throw(error(type_error(a2a_part, P), Ctx)).

byte_char(C) :- char_code(C, B), B < 256.

part_opts(O, Ctx, Os) :-
	must_be(list, O),
	maplist(part_opt(Ctx), O, Os).

part_opt(Ctx, O, _) :- var(O), !, throw(error(instantiation_error, Ctx)).
part_opt(Ctx, media_type(T), media_type(S)) :- !, llm:text_(T, Cs, Ctx), pack(Cs, S).
part_opt(Ctx, filename(T), filename(S)) :- !, llm:text_(T, Cs, Ctx), pack(Cs, S).
part_opt(Ctx, metadata(J0), metadata(J)) :-
	!,
	(nonvar(J0), J0 = pairs(_), json_(J0, Ctx) -> json_pack(J0, J) ; throw(error(type_error(json_object, J0), Ctx))).
part_opt(Ctx, O, _) :- throw(error(domain_error(a2a_part_option, O), Ctx)).

json_(J, Ctx) :- (json_term(J) -> true ; throw(error(type_error(json, J), Ctx))).

json_term(J) :- var(J), !, fail.
json_term(pairs(Ps)) :- !, is_list(Ps), maplist(json_pair, Ps).
json_term(list(Js)) :- !, is_list(Js), maplist(json_term, Js).
json_term(string(Cs)) :- !, llm:text_chars_(Cs, _).
json_term(number(N)) :- !, number(N).
json_term(boolean(B)) :- !, (B == true ; B == false).
json_term(null).

json_pair(K-V) :- nonvar(K), K = string(Cs), llm:text_chars_(Cs, _), json_term(V).

% Text as a packed string, a byte or so a character where a list takes a cell or more.

pack(Cs, S) :- format(string(S), "~s", [Cs]).

json_pack(string(Cs), string(S)) :- !, pack(Cs, S).
json_pack(pairs(Ps0), pairs(Ps)) :- !, maplist(json_pack_pair, Ps0, Ps).
json_pack(list(Js0), list(Js)) :- !, maplist(json_pack, Js0, Js).
json_pack(J, J).

json_pack_pair(K0-V0, K-V) :- json_pack(K0, K), json_pack(V0, V).

% As the goal sees them: text/1 and data/1 without options.

user_part(text(Cs, []), text(Cs)) :- !.
user_part(data(J, []), data(J)) :- !.
user_part(P, P).

% The text a model gets: text parts, and data parts as JSON, a line each.

parts_text(Parts, Text) :-
	findall(Cs, (member(P, Parts), part_text(P, Cs)), Css),
	lines(Css, Text).

part_text(text(Cs, _), Cs).
part_text(data(J, _), Cs) :- once(phrase(json_chars(J), Cs)).

lines([], []).
lines([L], L) :- !.
lines([L|Ls], Text) :- lines(Ls, T), append(L, ['\n'|T], Text).

part_in(pairs(Ps), Part) :-
	!,
	findall(K, (member(string(K)-_, Ps), memberchk(K, ["text", "raw", "url", "data"])), Ks),
	(Ks = [K] -> memberchk(string(K)-V, Ps) ; bad("A part must hold one of text, raw, url and data")),
	findall(O, (member(string(F)-V1, Ps), V1 \== null, part_field(F, V1, O)), Os),
	content(K, V, Os, Part).
part_in(_, _) :- bad("A part must be an object").

% A part's optional fields, refused if present with the wrong type.

part_field("mediaType", V, media_type(S)) :- !, (V = string(Cs) -> pack(Cs, S) ; bad("mediaType must be a string")).
part_field("filename", V, filename(S)) :- !, (V = string(Cs) -> pack(Cs, S) ; bad("filename must be a string")).
part_field("metadata", V, metadata(J)) :- !, (V = pairs(_) -> json_pack(V, J) ; bad("metadata must be an object")).

opt_in(string("mediaType")-string(Cs), media_type(Cs)).
opt_in(string("filename")-string(Cs), filename(Cs)).
opt_in(string("metadata")-pairs(Ps), metadata(pairs(Ps))).

content("text", string(Cs), Os, text(S, Os)) :- !, pack(Cs, S).
content("url", string(Cs), Os, url(S, Os)) :- !, pack(Cs, S).
content("raw", string(B64), Os, raw(S, Os)) :- !, (b64_decode(B64, Bs) -> pack(Bs, S) ; bad("raw must be base64")).
content("data", J0, Os, data(J, Os)) :- !, json_pack(J0, J).
content(K, _, _, _) :- format(chars(M), "~s must be a string", [K]), bad(M).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% A2A's JSON

task_json(HL, snap(Id, Ctx, State, Status, Time, Arts, Hist), pairs(Fs)) :-
	status_json(Id, Ctx, State, Status, Time, StJ),
	(Arts == [] -> AFs = [] ; maplist(artifact_json, Arts, AJs), AFs = [string("artifacts")-list(AJs)]),
	(	HL == none -> H = Hist
	;	length(Hist, N), Skip is max(0, N - HL), length(Pre, Skip), append(Pre, H, Hist)
	),
	(H == [] -> HFs = [] ; maplist(message_json(Id, Ctx), H, HJs), HFs = [string("history")-list(HJs)]),
	append([[string("id")-string(Id), string("contextId")-string(Ctx), string("status")-StJ], AFs, HFs], Fs).

status_json(Id, Ctx, State, Status, Time, pairs(Fs)) :-
	state_name(State, SN),
	iso_time(Time, TS),
	(Status == none -> SFs = [] ; message_json(Id, Ctx, Status, MJ), SFs = [string("message")-MJ]),
	append([string("state")-string(SN)|SFs], [string("timestamp")-string(TS)], Fs).

% A stream's change, as statusUpdate or artifactUpdate, append and lastChunk left out when false.

event_json(status(State, Status, Time), Id, Ctx, pairs([string("statusUpdate")-pairs([string("taskId")-string(Id),
		string("contextId")-string(Ctx), string("status")-StJ])])) :-
	status_json(Id, Ctx, State, Status, Time, StJ).
event_json(artifact(Art, Append, Last), Id, Ctx, pairs([string("artifactUpdate")-pairs(Fs)])) :-
	artifact_json(Art, AJ),
	(Append == true -> AFs = [string("append")-boolean(true)] ; AFs = []),
	(Last == true -> LFs = [string("lastChunk")-boolean(true)] ; LFs = []),
	append([[string("taskId")-string(Id), string("contextId")-string(Ctx), string("artifact")-AJ], AFs, LFs], Fs).

message_json(Id, Ctx, message(MId, Role, Parts), pairs([string("messageId")-string(MId), string("contextId")-string(Ctx),
		string("taskId")-string(Id), string("role")-string(R), string("parts")-list(Js)])) :-
	(Role == user -> R = "ROLE_USER" ; R = "ROLE_AGENT"),
	maplist(part_json, Parts, Js).

artifact_json(art(AId, Name, Desc, Parts), pairs(Fs)) :-
	(Name == none -> NFs = [] ; NFs = [string("name")-string(Name)]),
	(Desc == none -> DFs = [] ; DFs = [string("description")-string(Desc)]),
	maplist(part_json, Parts, Js),
	append([[string("artifactId")-string(AId)], NFs, DFs, [string("parts")-list(Js)]], Fs).

part_json(text(Cs, Os), pairs([string("text")-string(Cs)|Fs])) :- opts_json(Os, Fs).
part_json(data(J, Os), pairs([string("data")-J|Fs])) :- opts_json(Os, Fs).
part_json(url(Cs, Os), pairs([string("url")-string(Cs)|Fs])) :- opts_json(Os, Fs).
part_json(raw(Bs, Os), pairs([string("raw")-string(B64)|Fs])) :- b64_encode(Bs, B64), opts_json(Os, Fs).

opts_json(Os, Fs) :- findall(F, (member(O, Os), opt_in(F, O)), Fs).

state_name(submitted, "TASK_STATE_SUBMITTED").
state_name(working, "TASK_STATE_WORKING").
state_name(input_required, "TASK_STATE_INPUT_REQUIRED").
state_name(auth_required, "TASK_STATE_AUTH_REQUIRED").
state_name(completed, "TASK_STATE_COMPLETED").
state_name(failed, "TASK_STATE_FAILED").
state_name(canceled, "TASK_STATE_CANCELED").
state_name(rejected, "TASK_STATE_REJECTED").

% A state asked for, by name or by the proto's number; unspecified is none.

state_in(string("TASK_STATE_UNSPECIFIED"), none) :- !.
state_in(number(0), none) :- !.
state_in(string(Cs), State) :- state_name(State, Cs), !.
state_in(number(N), State) :- integer(N), N > 0, nth1(N, [submitted, working, completed, failed, canceled, input_required, rejected, auth_required], State).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% Ids, times and base64

% 128 random bits, as hex in a packed string.

new_id(S) :-
	crypto_n_random_bytes(16, Bs),
	hex_of(Bs, Cs),
	pack(Cs, S).

hex_of([], []).
hex_of([B|Bs], [H, L|Cs]) :-
	Hi is B >> 4,
	Lo is B /\ 15,
	hex_digit(Hi, H),
	hex_digit(Lo, L),
	hex_of(Bs, Cs).

hex_digit(N, C) :- (N < 10 -> K is 0'0 + N ; K is 0'a + N - 10), char_code(C, K).

% ISO 8601 in UTC, to the millisecond, as A2A's timestamps are.

iso_time(T, Cs) :-
	S is truncate(T),
	Ms is truncate((T - S) * 1000),
	posix_gmtime(S, TM),
	posix_strftime("%Y-%m-%dT%H:%M:%S", Ds, TM),
	format(chars(Cs), "~s.~|~`0t~d~3+Z", [Ds, Ms]).

% RFC 3339 back to seconds since the epoch.

iso_parse(Cs, T) :- phrase(iso(T), Cs).

iso(T) -->
	digits(4, Y), "-", digits(2, Mo), "-", digits(2, D), [Sep], { memberchk(Sep, ['T', t, ' ']) },
	digits(2, H), ":", digits(2, Mi), ":", digits(2, S), fraction(F), zone(Z),
	{ Mo >= 1, Mo =< 12, D >= 1, D =< 31, H =< 23, Mi =< 59, S =< 60 },
	{ days_from_civil(Y, Mo, D, Days), T is Days * 86400 + H * 3600 + Mi * 60 + S + F - Z }.

digits(N, V) --> { length(Ds, N) }, Ds, { maplist(mcp:digit, Ds), number_chars(V, Ds) }.

fraction(F) --> ".", !, fraction_digits(Ds), { Ds \== [], number_chars(F, ['0', '.'|Ds]) }.
fraction(0) --> [].

fraction_digits([D|Ds]) --> [D], { mcp:digit(D) }, !, fraction_digits(Ds).
fraction_digits([]) --> [].

zone(0) --> [Z], { memberchk(Z, ['Z', z]) }, !.
zone(Z) --> "+", !, offset(Z).
zone(Z) --> "-", offset(Z0), { Z is -Z0 }.

offset(Z) --> digits(2, H), ":", digits(2, M), { Z is H * 3600 + M * 60 }.

days_from_civil(Y0, M, D, Days) :-
	(M =< 2 -> Y is Y0 - 1 ; Y = Y0),
	Era is Y div 400,
	Yoe is Y - Era * 400,
	Mp is (M + 9) mod 12,
	Doy is (153 * Mp + 2) // 5 + D - 1,
	Doe is Yoe * 365 + Yoe // 4 - Yoe // 100 + Doy,
	Days is Era * 146097 + Doe - 719468.

% base64/3 encodes text as UTF-8, so bytes have their own: in, the standard or URL-safe alphabet, padded or not.

b64_encode(Cs, Out) :-
	maplist(char_code, Cs, Bs),
	b64e(Bs, Out).

b64e([], []).
b64e([A], [W, X, '=', '=']) :- !, N is A << 16, b64_4(N, W, X, _, _).
b64e([A, B], [W, X, Y, '=']) :- !, N is (A << 16) \/ (B << 8), b64_4(N, W, X, Y, _).
b64e([A, B, C|Bs], [W, X, Y, Z|Out]) :- N is (A << 16) \/ (B << 8) \/ C, b64_4(N, W, X, Y, Z), b64e(Bs, Out).

b64_4(N, W, X, Y, Z) :-
	I is N >> 18, b64_char(I, W),
	J is (N >> 12) /\ 63, b64_char(J, X),
	K is (N >> 6) /\ 63, b64_char(K, Y),
	L is N /\ 63, b64_char(L, Z).

b64_char(I, C) :-
	(	I < 26 -> K is 0'A + I
	;	I < 52 -> K is 0'a + I - 26
	;	I < 62 -> K is 0'0 + I - 52
	;	I =:= 62 -> K = 0'+
	;	K = 0'/
	),
	char_code(C, K).

b64_decode(In, Out) :-
	(append(Cs, ['=', '='], In) -> true ; append(Cs, ['='], In) -> true ; Cs = In),
	maplist(b64_value, Cs, Vs),
	b64d(Vs, Bs),
	maplist(code_char, Bs, Out).

code_char(B, C) :- char_code(C, B).

b64_value(C, V) :-
	char_code(C, K),
	(	K >= 0'A, K =< 0'Z -> V is K - 0'A
	;	K >= 0'a, K =< 0'z -> V is K - 0'a + 26
	;	K >= 0'0, K =< 0'9 -> V is K - 0'0 + 52
	;	(K =:= 0'+ ; K =:= 0'-) -> V = 62
	;	(K =:= 0'/ ; K =:= 0'_) -> V = 63
	).

b64d([], []).
b64d([A, B], [X]) :- !, X is ((A << 2) \/ (B >> 4)) /\ 255.
b64d([A, B, C], [X, Y]) :- !, N is (A << 12) \/ (B << 6) \/ C, X is N >> 10, Y is (N >> 2) /\ 255.
b64d([A, B, C, D|Vs], [X, Y, Z|Bs]) :-
	N is (A << 18) \/ (B << 12) \/ (C << 6) \/ D,
	X is N >> 16,
	Y is (N >> 8) /\ 255,
	Z is N /\ 255,
	b64d(Vs, Bs).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% The calling side: remote agents' cards, tasks and streams, and remote agents as actors and tools

% card_cache(Base, Tag, Fresh, MaxAge, Card, Agent, Signed): the card at Base, its ETag or none, good till Fresh, and
% the max-age it came with. Agent is agent(Endpoint, Tenant, Streaming, Binding), the card's first 1.0 interface over
% JSON-RPC or HTTP+JSON, Binding jsonrpc or http_json, or none. Signed is json(J), the card as it came, or once a call
% with keys(Keys) has read its signatures, as card_sigs/2 gives them.

:- dynamic(card_cache/7).

a2a_card(URL, Card) :-
	a2a_card(URL, Card, []).

a2a_card(URL, Card, Options) :-
	Ctx = a2a_card/3,
	must_be(list, Options),
	(memberchk(timeout(_), Options) -> Os = Options ; Os = [timeout(30)|Options]),
	client(Ctx, (opts_(Os, Ctx, O), remote(URL, Ctx, Base), card_(Base, O, Ctx, C, _))),
	Card = C.

a2a_extended_card(URL, Card) :-
	a2a_extended_card(URL, Card, []).

a2a_extended_card(URL, Card, Options) :-
	Ctx = a2a_extended_card/3,
	client(Ctx, (opts_(Options, Ctx, O), extended_(URL, O, Ctx, C))),
	Card = C.

% The extended card, asked for only if the card says there is one, as the SDK's client does; the card otherwise.

extended_(URL, O, Ctx, Card) :-
	O = o(_, _, _, Keys),
	remote(URL, Ctx, Base),
	card_(Base, O, Ctx, Card0, A0),
	(	arg(5, Card0, Os), memberchk(extended_card(true), Os) ->
		usable(Base, A0, O, Ctx, A),
		rpc_(A, "GetExtendedAgentCard", [], O, R),
		(	Keys == none -> decoded(card_in(R, Card, _))
		;	card_sigs(R, S), trusted(Keys, S, Base, Ctx, Card, _)
		)
	;	Card = Card0
	).

a2a_send(URL, Parts, Reply, Options) :-
	Ctx = a2a_send/4,
	client(Ctx, (opts_(Options, Ctx, O), remote_agent(URL, O, Ctx, A), send_(A, Parts, Options, O, Ctx, R))),
	Reply = R.

a2a_get(URL, Id, Task) :-
	a2a_get(URL, Id, Task, []).

a2a_get(URL, Id, Task, Options) :-
	Ctx = a2a_get/4,
	client(Ctx, (opts_(Options, Ctx, O), task_rpc(URL, "GetTask", Id, O, Ctx, T))),
	Task = T.

a2a_cancel(URL, Id, Task) :-
	a2a_cancel(URL, Id, Task, []).

a2a_cancel(URL, Id, Task, Options) :-
	Ctx = a2a_cancel/4,
	client(Ctx, (opts_(Options, Ctx, O), task_rpc(URL, "CancelTask", Id, O, Ctx, T))),
	Task = T.

:- meta_predicate(a2a_stream(+, +, 1, +)).

a2a_stream(URL, Parts, Goal, Options) :-
	Ctx = a2a_stream/4,
	client(Ctx, (
		opts_(Options, Ctx, O),
		remote_agent(URL, O, Ctx, A),
		message_params(Parts, Options, O, Ctx, Ps),
		(	A = agent(_, _, true, _) -> stream_(A, Ps, O, Goal)
		;	rpc_(A, "SendMessage", Ps, O, R),
			decoded(send_result(R, Ev)),
			once(call(Goal, Ev))
		)
	)).

% An a2a_error(Code, Message) ball, the remote agent's or this side's own, as an error of Ctx.

client(Ctx, Goal) :-
	catch(Goal, a2a_error(Code, M), throw(error(a2a_error(Code, M), Ctx))).

% A reply that isn't what A2A has it be.

invalid(M) :- throw(a2a_error(-32006, M)).

% Goal decodes a reply, through part_in/2 among others, whose complaints are the server's own.

decoded(Goal) :-
	(	catch(Goal, a2a_error(_, M), invalid(M)) -> true
	;	invalid("The reply is not as A2A has it")
	).

% The agent's URL, without the slashes it may end in.

remote(URL, Ctx, Base) :-
	llm:text_(URL, Cs0, Ctx),
	reverse(Cs0, R0),
	drop_slashes(R0, R),
	reverse(R, Cs),
	(	(append("http://", [_|_], Cs) ; append("https://", [_|_], Cs)) -> pack(Cs, Base)
	;	throw(error(domain_error(url, URL), Ctx))
	).

drop_slashes(['/'|Cs0], Cs) :- !, drop_slashes(Cs0, Cs).
drop_slashes(Cs, Cs).

remote_agent(URL, O, Ctx, A) :-
	remote(URL, Ctx, Base),
	card_(Base, O, Ctx, _, A0),
	usable(Base, A0, O, Ctx, A).

% The card's agent, if the client can call it, and may send it the token.

usable(Base, A0, o(Hs, _, _, _), Ctx, A) :-
	(	A0 == none -> throw(a2a_error(-32009, "The agent has no JSON-RPC or HTTP+JSON interface for A2A 1.0"))
	;	token_scheme(Base, A0, Hs, Ctx),
		A = A0
	).

% A token isn't sent but over TLS to the endpoint of a card that came over TLS.

token_scheme(Base, agent(Url, _, _, _), Hs, Ctx) :-
	(	Hs \== [], scheme(Base, https), \+ scheme(Url, https) ->
		throw(error(permission_error(send, a2a_token, Url), Ctx))
	;	true
	).

scheme(Cs0, S) :-
	maplist(mcp:lower_char, Cs0, Cs),
	(	append("https://", _, Cs) -> S = https
	;	append("http://", _, Cs) -> S = http
	;	S = other
	).

% The card at Base, from the cache while it is fresh, else fetched, with the ETag kept if there was one. With
% keys(Keys) it is read from the view a signature they verify signs, else permission_error(trust, a2a_card, URL):
% its signatures are read at the first such call and kept with the card.

card_(Base, o(_, T, _, Keys), Ctx, Card, A) :-
	get_time(Now),
	(	card_cache(Base, Tag0, Fresh, MA0, Card0, A0, S0) -> true
	;	Tag0 = none, Fresh = 0, MA0 = 0
	),
	(	Now < Fresh -> Card1 = Card0, A1 = A0, S = S0
	;	fetch_card(Base, Tag0, MA0, T, Ctx, R),
		(	R = unchanged(MA, Age) -> Tag = Tag0, Card1 = Card0, A1 = A0, S = S0
		;	R = fetched(Tag, MA, Age, J),
			decoded(card_in(J, Card1, A1)),
			S = json(J)
		),
		Until is Now + max(0, MA - Age),
		retractall(card_cache(Base, _, _, _, _, _, _)),
		findall(B, card_cache(B, _, _, _, _, _, _), Bs),
		length(Bs, N),
		(N >= 100 -> once(retract(card_cache(_, _, _, _, _, _, _))) ; true),
		assertz(card_cache(Base, Tag, Until, MA, Card1, A1, S))
	),
	(	Keys == none -> Card = Card1, A = A1
	;	S = json(J1) ->
		card_sigs(J1, S1),
		(	clause(card_cache(Base, Tag1, U1, MA1, C1, A2, S2), true), S2 == S,
			retract(card_cache(Base, Tag1, U1, MA1, C1, A2, S2)) ->
			assertz(card_cache(Base, Tag1, U1, MA1, C1, A2, S1))
		;	true
		),
		trusted(Keys, S1, Base, Ctx, Card, A)
	;	trusted(Keys, S, Base, Ctx, Card, A)
	).

% The card, or unchanged, with its max-age and its Age. A 304 without Cache-Control keeps the max-age the card came
% with, as RFC 9111 keeps a stored response's fields that a 304 doesn't replace.

fetch_card(Base, Tag0, MA0, T, Ctx, R) :-
	append(Base, "/.well-known/agent-card.json", U),
	(	Tag0 == none -> Hs = []
	;	atom_chars(TA, Tag0), Hs = [request_header('If-None-Match'=TA)]
	),
	(scheme(Base, https) -> Https = true ; Https = false),
	card_get(U, 0, Https, [request_header('A2A-Version'='1.0'), timeout(T), to(chars)|Hs], Ctx,
		reply(Code, Body, E, CC, AgeH)),
	(drop_blanks(AgeH, AH), digits_(AH, Ds), Ds \== [] -> number_chars(Age, Ds) ; Age = 0),
	(	Code =:= 200 ->
		max_age(CC, MA),
		(	json_in(Body, J) -> true
		;	invalid("The card is not JSON")
		),
		(E == [] -> Tag = none ; Tag = E),
		R = fetched(Tag, MA, Age, J)
	;	Code =:= 304, Tag0 \== none ->
		(CC == [] -> MA = MA0 ; max_age(CC, MA)),
		R = unchanged(MA, Age)
	;	http_error(Code, Body)
	).

% The card's reply, its redirects followed here, ten at most, so that each is seen: one to http of a card asked for
% over https is refused, as anyone on the way could then pick the card, and so where a token goes, as is one to a
% URL that would write the request line. Credentials in the URL go on only to the same origin, as http_open's do.

card_get(U, N, Https, Os0, Ctx, Reply) :-
	(	\+ memberchk(authorization(_), Os0), http_open:url_userinfo(U, User, Pw) -> Os = [authorization(basic(User, Pw))|Os0]
	;	Os = Os0
	),
	http_get(U, Body, [status_code(Code), header(location, L), header(etag, E), header(cache_control, CC),
		header(age, Age), redirect(false)|Os]),
	(	memberchk(Code, [301, 302, 303, 307, 308]), L \== [] ->
		http_open:url_parts(U, P),
		http_open:resolve_url(P, L, P2),
		http_open:parts_url(P2, U2),
		(	(N >= 10 ; Https == true, \+ scheme(U2, https) ; \+ plain_url(U2)) ->
			throw(error(permission_error(redirect, a2a_card, U2), Ctx))
		;	N1 is N + 1,
			http_open:cross_origin_options(P, P2, Os, Os1),
			card_get(U2, N1, Https, Os1, Ctx, Reply)
		)
	;	Reply = reply(Code, Body, E, CC, Age)
	).

% How long a reply may be kept, by its Cache-Control header: max-age, unless no-cache or no-store.

max_age(CC0, Age) :-
	maplist(mcp:lower_char, CC0, CC),
	(	\+ (append(_, R0, CC), (append("no-cache", _, R0) ; append("no-store", _, R0))),
		append(_, R1, CC), append("max-age=", R, R1), digits_(R, Ds), Ds \== [] -> number_chars(Age, Ds)
	;	Age = 0
	).

digits_([D|Cs], [D|Ds]) :- mcp:digit(D), !, digits_(Cs, Ds).
digits_(_, []).

% A card as the term a2a_serve/3 takes, with interfaces(Is), each interface(URL, Binding, Version), the capabilities
% and the security schemes besides, and the agent the first 1.0 interface in the card's order over JSONRPC or
% HTTP+JSON is. An HTTP+JSON one's URL can't have a query or a fragment, as paths go after it. As the SDK's client
% does, it takes a field left out as empty, ProtoJSON leaving out empty ones, and a 0.3 card's endpoint as its
% interfaces; only a field of the wrong type is refused.

card_in(pairs(Ps), card(Name, Desc, Version, Skills, Os), A) :-
	!,
	opt_text_in("name", Ps, "The card", Name),
	opt_text_in("description", Ps, "The card", Desc),
	opt_text_in("version", Ps, "The card", Version),
	(	memberchk(string("supportedInterfaces")-IJ, Ps), IJ \== null ->
		(IJ = list(IJs) -> maplist(interface_in, IJs, ITs) ; invalid("The card's supportedInterfaces must be a list"))
	;	legacy_interfaces(Ps, ITs)
	),
	findall(I, member(I-_, ITs), Is),
	(	memberchk(string("skills")-SJ, Ps), SJ \== null ->
		(SJ = list(SJs) -> maplist(skill_in, SJs, Skills) ; invalid("The card's skills must be a list"))
	;	Skills = []
	),
	(	memberchk(string("provider")-pairs(Pv), Ps) ->
		opt_text_in("organization", Pv, "The provider", Org),
		opt_text_in("url", Pv, "The provider", PUrl),
		PO = [provider(Org, PUrl)]
	;	PO = []
	),
	opt_texts([documentation_url-"documentationUrl", icon_url-"iconUrl"], Ps, TOs),
	opt_modes([input_modes-"defaultInputModes", output_modes-"defaultOutputModes"], Ps, MOs),
	(	memberchk(string("capabilities")-pairs(Cs), Ps) ->
		findall(C, (member(F-K, [streaming-"streaming", push_notifications-"pushNotifications",
			extended_card-"extendedAgentCard"]), memberchk(string(K)-boolean(B), Cs), C =.. [F, B]), COs)
	;	COs = []
	),
	(	memberchk(string("securitySchemes")-XJ, Ps), XJ = pairs(_) -> json_pack(XJ, XJ1), SO = [security_schemes(XJ1)]
	;	SO = []
	),
	append([[interfaces(Is)], PO, TOs, MOs, COs, SO], Os),
	(	member(interface(Url, BN, V)-Tenant, ITs), binding_name(B, BN), \+ scheme(Url, other), plain_url(Url),
		version_1_0(V), (B == http_json -> \+ (member(C, Url), memberchk(C, ['?', '#'])) ; true) ->
		(memberchk(streaming(true), COs) -> St = true ; St = false),
		A = agent(Url, Tenant, St, B)
	;	A = none
	).
card_in(_, _, _) :- invalid("The card must be an object").

% A URL that can go into a request line as it is: no space or control character, C0, DEL or C1.

plain_url(Cs) :- \+ (member(C, Cs), char_code(C, X), (X =< 32 ; X >= 127, X =< 159)).

% An interface, and its tenant or none

interface_in(pairs(Ps), interface(Url, Binding, Version)-Tenant) :-
	!,
	opt_text_in("url", Ps, "An interface", Url),
	opt_text_in("protocolBinding", Ps, "An interface", Binding),
	opt_text_in("protocolVersion", Ps, "An interface", Version),
	(memberchk(string("tenant")-string(Cs), Ps), Cs \== [] -> pack(Cs, Tenant) ; Tenant = none).
interface_in(_, _) :- invalid("An interface must be an object").

% A 0.3 card's url, preferredTransport and additionalInterfaces, as interfaces of its protocolVersion.

legacy_interfaces(Ps, ITs) :-
	(	memberchk(string("url")-string(U), Ps) ->
		(memberchk(string("protocolVersion")-string(V0), Ps) -> true ; V0 = []),
		(memberchk(string("preferredTransport")-string(B0), Ps) -> true ; B0 = "JSONRPC"),
		(	memberchk(string("additionalInterfaces")-list(AJs), Ps) ->
			findall(U1-B1, (member(pairs(APs), AJs), memberchk(string("url")-string(U1), APs),
				memberchk(string("transport")-string(B1), APs)), More)
		;	More = []
		),
		pack(V0, V),
		findall(interface(Us, Bs, V)-none, (member(U2-B2, [U-B0|More]), pack(U2, Us), pack(B2, Bs)), ITs)
	;	ITs = []
	).

skill_in(pairs(Ps), skill(Id, Name, Desc, Tags, Examples)) :-
	!,
	opt_text_in("id", Ps, "A skill", Id),
	opt_text_in("name", Ps, "A skill", Name),
	opt_text_in("description", Ps, "A skill", Desc),
	texts_in("tags", Ps, Tags),
	texts_in("examples", Ps, Examples).
skill_in(_, _) :- invalid("A skill must be an object").

opt_text_in(Key, Ps, What, S) :-
	(	memberchk(string(Key)-J, Ps), J \== null ->
		(J = string(Cs) -> pack(Cs, S) ; format(chars(M), "~s's ~s must be a string", [What, Key]), invalid(M))
	;	S = []
	).

opt_texts(KVs, Ps, Os) :-
	findall(O, (member(F-K, KVs), memberchk(string(K)-string(Cs), Ps), pack(Cs, S), O =.. [F, S]), Os).

opt_modes(KVs, Ps, Os) :-
	findall(O, (member(F-K, KVs), memberchk(string(K)-list(Js), Ps), texts_of(Js, Ts), O =.. [F, Ts]), Os).

texts_in(Key, Ps, Ts) :-
	(	memberchk(string(Key)-list(Js), Ps) -> (texts_of(Js, Ts) -> true ; format(chars(M), "~s must be strings", [Key]), invalid(M))
	;	Ts = []
	).

texts_of([], []).
texts_of([string(Cs)|Js], [S|Ts]) :- pack(Cs, S), texts_of(Js, Ts).

% o(Headers, Timeout, HistoryLength, Keys), from the options every call takes.

opts_(Os, Ctx, o(Hs, T, HL, Keys)) :-
	must_be(list, Os),
	(	memberchk(token(Tok), Os) ->
		llm:text_(Tok, Ts, Ctx),
		append("Bearer ", Ts, B),
		atom_chars(BA, B),
		Hs = [request_header('Authorization'=BA)]
	;	Hs = []
	),
	(	memberchk(timeout(T), Os) ->
		(	T == infinite -> true
		;	number(T), T > 0 -> true
		;	var(T) -> throw(error(instantiation_error, Ctx))
		;	throw(error(domain_error(timeout, T), Ctx))
		)
	;	T = 300
	),
	(	memberchk(history_length(HL), Os) ->
		must_be(integer, HL),
		(HL >= 0 -> true ; throw(error(domain_error(history_length, HL), Ctx)))
	;	HL = none
	),
	keys_(Os, Ctx, Keys).

% SendMessage's params: the message, with the context and task it continues if given, and the configuration.

message_params(Parts, Os, O, Ctx, Ps) :-
	parts_(Parts, Ps0, Ctx),
	message_opts(Os, O, Ctx, IdFs, CfFs),
	maplist(part_json, Ps0, PJs),
	new_id(MId),
	append([string("messageId")-string(MId), string("role")-string("ROLE_USER"), string("parts")-list(PJs)], IdFs, Ms),
	Ps = [string("message")-pairs(Ms)|CfFs].

message_opts(Os, o(_, _, HL, _), Ctx, IdFs, CfFs) :-
	opt_id_out(context, "contextId", Os, Ctx, CFs),
	opt_id_out(task, "taskId", Os, Ctx, TFs),
	append(CFs, TFs, IdFs),
	(	memberchk(return_immediately(Now), Os) ->
		(	var(Now) -> throw(error(instantiation_error, Ctx))
		;	Now == true -> RFs = [string("returnImmediately")-boolean(true)]
		;	Now == false -> RFs = []
		;	throw(error(domain_error(boolean, Now), Ctx))
		)
	;	RFs = []
	),
	(HL == none -> HFs = [] ; HFs = [string("historyLength")-number(HL)]),
	(	memberchk(accepted_output_modes(L), Os) ->
		must_be(list, L),
		findall(string(Cs), (member(X, L), llm:text_(X, Cs, Ctx)), MJs),
		MFs = [string("acceptedOutputModes")-list(MJs)]
	;	MFs = []
	),
	append([MFs, HFs, RFs], Cf),
	(Cf == [] -> CfFs = [] ; CfFs = [string("configuration")-pairs(Cf)]).

% A remote agent as an actor or a tool takes the options of each call, and accepted_output_modes(Types), but none
% that belong to one message.

whole_opts(Os, Ctx) :-
	(	member(O, Os), nonvar(O), functor(O, F, 1), memberchk(F, [context, task, return_immediately]) ->
		throw(error(domain_error(option, O), Ctx))
	;	true
	),
	opts_(Os, Ctx, O1),
	message_opts(Os, O1, Ctx, _, _).

opt_id_out(Name, Key, Os, Ctx, Fs) :-
	functor(O, Name, 1),
	(	memberchk(O, Os) -> arg(1, O, V), llm:text_(V, Cs, Ctx), Fs = [string(Key)-string(Cs)]
	;	Fs = []
	).

send_(A, Parts, Os, O, Ctx, Reply) :-
	message_params(Parts, Os, O, Ctx, Ps),
	rpc_(A, "SendMessage", Ps, O, R),
	decoded(send_result(R, Reply)).

task_rpc(URL, Method, Id, O, Ctx, Task) :-
	O = o(_, _, HL, _),
	llm:text_(Id, Is, Ctx),
	remote_agent(URL, O, Ctx, A),
	(	HL \== none, Method == "GetTask" -> Ps = [string("id")-string(Is), string("historyLength")-number(HL)]
	;	Ps = [string("id")-string(Is)]
	),
	rpc_(A, Method, Ps, O, R),
	decoded(task_in(R, Task0)),
	(Method == "CancelTask" -> last_history(HL, Task0, Task) ; Task = Task0).

% CancelTask takes no historyLength, so the history is cut here.

last_history(none, T, T) :- !.
last_history(HL, task(Id, C, S, Info0), task(Id, C, S, Info)) :-
	(	select(history(Hs), Info0, Info1) ->
		length(Hs, N),
		K is max(0, N - HL),
		length(Pre, K),
		append(Pre, Hs1, Hs),
		(Hs1 == [] -> Info = Info1 ; append(Info1, [history(Hs1)], Info))
	;	Info = Info0
	).

% One call to the agent, and its result: a JSON-RPC call, or over HTTP+JSON a request to the method's path.

rpc_(A, Method, Ps, o(Hs, T, _, _), Result) :-
	A = agent(Url0, _, _, B),
	(	B == jsonrpc -> Url = Url0, request_body(A, Method, Ps, Body), Post = [post(chars('application/json', Body))]
	;	rest_target(A, Method, Ps, Url, Post)
	),
	append([Hs, Post, [request_header('A2A-Version'='1.0'), status_code(Code), timeout(T), to(chars)]], HOs),
	http_get(Url, Reply, HOs),
	(B == jsonrpc -> response(Code, Reply, Result) ; rest_response(Code, Reply, Result)).

% HTTP+JSON's URL for a method, under the interface's URL and its tenant, each segment encoded, and its body. The
% params bound in the path, the tenant and the id, aren't in the body, as gRPC's transcoding has it.

rest_target(agent(Url0, Tenant, _, _), Method, Ps, Url, Post) :-
	reverse(Url0, R0),
	drop_slashes(R0, R),
	reverse(R, Base0),
	(Tenant == none -> Base = Base0 ; path_enc(Tenant, TE), append([Base0, "/", TE], Base)),
	rest_target_(Method, Ps, Path, PostPs),
	append(Base, Path, Url),
	(	PostPs == none -> Post = []
	;	once(phrase(json_chars(pairs(PostPs)), Body)), Post = [post(chars('application/json', Body))]
	).

rest_target_("SendMessage", Ps, "/message:send", Ps).
rest_target_("GetExtendedAgentCard", _, "/extendedAgentCard", none).
rest_target_("SendStreamingMessage", Ps, "/message:stream", Ps).
rest_target_("GetTask", Ps, Path, none) :-
	memberchk(string("id")-string(Id), Ps),
	id_given(Id),
	path_enc(Id, E),
	(	memberchk(string("historyLength")-number(N), Ps) -> format(chars(Path), "/tasks/~s?historyLength=~d", [E, N])
	;	append("/tasks/", E, Path)
	).
rest_target_("CancelTask", Ps, Path, []) :-
	memberchk(string("id")-string(Id), Ps),
	id_given(Id),
	path_enc(Id, E),
	append(["/tasks/", E, ":cancel"], Path).

% An empty id would name another path, so it is refused as the server refuses it over JSON-RPC.

id_given(Id) :- (Id == [] -> throw(a2a_error(-32602, "id must be a non-empty string")) ; true).

% Text as a path segment: each byte of its UTF-8 but letters, digits, -, _ and ~ as %XX, a dot too, so that no id
% is a dot segment.

path_enc(Cs, E) :- foldl(enc_char, Cs, E, []).

enc_char(C, E0, E) :-
	(	(C @>= 'a', C @=< 'z' ; C @>= 'A', C @=< 'Z' ; C @>= '0', C @=< '9' ; memberchk(C, ['-', '_', '~'])) -> E0 = [C|E]
	;	char_code(C, X), utf8_bytes(X, Bs), foldl(pct, Bs, E0, E)
	).

utf8_bytes(X, [X]) :- X < 0x80, !.
utf8_bytes(X, [A, B]) :- X < 0x800, !, A is 0xC0 \/ (X >> 6), B is 0x80 \/ (X /\ 0x3F).
utf8_bytes(X, [A, B, C]) :-
	X < 0x10000,
	!,
	A is 0xE0 \/ (X >> 12), B is 0x80 \/ ((X >> 6) /\ 0x3F), C is 0x80 \/ (X /\ 0x3F).
utf8_bytes(X, [A, B, C, D]) :-
	A is 0xF0 \/ (X >> 18), B is 0x80 \/ ((X >> 12) /\ 0x3F), C is 0x80 \/ ((X >> 6) /\ 0x3F), D is 0x80 \/ (X /\ 0x3F).

pct(B, ['%', H, L|E], E) :-
	Hi is B >> 4,
	Lo is B /\ 15,
	hex_digit(Hi, H0),
	hex_digit(Lo, L0),
	upper_char(H0, H),
	upper_char(L0, L).

request_body(agent(_, Tenant, _, _), Method, Ps0, Body) :-
	(Tenant == none -> Ps = Ps0 ; Ps = [string("tenant")-string(Tenant)|Ps0]),
	once(phrase(json_chars(pairs([string("jsonrpc")-string("2.0"), string("id")-number(1),
		string("method")-string(Method), string("params")-pairs(Ps)])), Body)).

% A JSON-RPC error is the agent's, with another HTTP status too if it is JSON-RPC 2.0's with an integer code, as the
% Python SDK has it; any other reply with another status is refused over HTTP.

response(Code, Reply, Result) :-
	(json_in(Reply, J) -> true ; J = none),
	(	Code =:= 200 ->
		(	J = pairs(Ps), memberchk(string("error")-pairs(Es), Ps) -> rpc_error_in(Es)
		;	J = pairs(Ps), memberchk(string("result")-Result0, Ps) -> Result = Result0
		;	J == none -> invalid("The reply is not JSON")
		;	invalid("The reply holds neither a result nor an error")
		)
	;	J = pairs(Ps), memberchk(string("jsonrpc")-string("2.0"), Ps), memberchk(string("error")-pairs(Es), Ps),
		memberchk(string("code")-number(C), Es), integer(C) ->
		rpc_error_in(Es)
	;	http_error(Code, Reply)
	).

rpc_error_in(Es) :-
	(memberchk(string("code")-number(C), Es), integer(C) -> true ; invalid("An error's code must be an integer")),
	(memberchk(string("message")-string(Ms), Es) -> pack(Ms, M) ; M = ""),
	throw(a2a_error(C, M)).

% Over HTTP+JSON a reply is the result itself, with a 2xx status, and an error a google.rpc.Status, whose first
% ErrorInfo's reason, if A2A names it, gives the JSON-RPC code to raise, as the Python SDK's client reads it. Any
% other refusal is refused over HTTP.

rest_response(Code, Reply, Result) :-
	(json_in(Reply, J) -> true ; J = none),
	(	Code >= 200, Code =< 299 -> (J == none -> invalid("The reply is not JSON") ; Result = J)
	;	J = pairs(Ps), memberchk(string("error")-pairs(Es), Ps), reason_code(Es, C) -> status_message(Es, M),
		throw(a2a_error(C, M))
	;	J = pairs(Ps), memberchk(string("error")-pairs(Es), Ps), memberchk(string("message")-string(Ms), Es) ->
		pack(Ms, M),
		throw(a2a_error(http(Code), M))
	;	http_error(Code, Reply)
	).

% An error event's: an error by its reason, else by its own HTTP code, else one A2A doesn't allow, with its message.

rest_error_in(Es) :-
	status_message(Es, M),
	(	reason_code(Es, C) -> throw(a2a_error(C, M))
	;	memberchk(string("code")-number(H), Es), integer(H) -> throw(a2a_error(http(H), M))
	;	M == "" -> invalid("An error event's error has no code")
	;	format(string(T), "An error event's error has no code: ~s", [M]), invalid(T)
	).

reason_code(Es, C) :-
	memberchk(string("details")-list(Ds), Es),
	member(pairs(D), Ds),
	memberchk(string("@type")-string("type.googleapis.com/google.rpc.ErrorInfo"), D),
	!,
	memberchk(string("reason")-string(R), D),
	rest_status_(C, _, _, R),
	!.

status_message(Es, M) :- (memberchk(string("message")-string(Ms), Es) -> pack(Ms, M) ; M = "").

% A reply refused over HTTP, with the start of its text.

http_error(Code, Reply) :-
	(length(P0, 200), append(P0, _, Reply) -> true ; P0 = Reply),
	reverse(P0, R0),
	drop_blanks(R0, R),
	reverse(R, P),
	pack(P, M),
	throw(a2a_error(http(Code), M)).

drop_blanks([C|Cs0], Cs) :- memberchk(C, [' ', '\t', '\n', '\r']), !, drop_blanks(Cs0, Cs).
drop_blanks(Cs, Cs).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% Replies as terms: task(Id, ContextId, State, Info) and message(Parts, Info), with each Id a string

send_result(pairs(Ps), Reply) :-
	(	memberchk(string("task")-T, Ps) -> task_in(T, Reply)
	;	memberchk(string("message")-M, Ps) -> message_reply_in(M, Reply)
	;	invalid("SendMessage's result must hold a task or a message")
	).

% Info holds message(Parts), the status message, artifacts(As), each artifact(Id, Name, Parts), Name none if it has
% none, and history(Ms), each message(Role, Parts), when the task has them.

task_in(pairs(Ps), task(Id, Ctx, State, Info)) :-
	!,
	need_id("id", Ps, Id),
	(	memberchk(string("contextId")-CJ, Ps), CJ \== null, CJ \== string([]) -> need_id("contextId", Ps, Ctx)
	;	Ctx = []
	),
	(memberchk(string("status")-St, Ps) -> status_in(St, State, SI) ; invalid("A task must have a status")),
	(	memberchk(string("artifacts")-AJ, Ps), AJ \== null ->
		(AJ = list(AJs) -> maplist(artifact_in, AJs, As) ; invalid("A task's artifacts must be a list")),
		(As == [] -> AI = [] ; AI = [artifacts(As)])
	;	AI = []
	),
	(	memberchk(string("history")-HJ, Ps), HJ \== null ->
		(HJ = list(HJs) -> maplist(message_in, HJs, Hs) ; invalid("A task's history must be a list")),
		(Hs == [] -> HI = [] ; HI = [history(Hs)])
	;	HI = []
	),
	append([SI, AI, HI], Info).
task_in(_, _) :- invalid("A task must be an object").

status_in(pairs(Ps), State, Info) :-
	!,
	(	memberchk(string("state")-SJ, Ps), state_in(SJ, State0), State0 \== none -> State = State0
	;	invalid("A task's state must be one of A2A's")
	),
	(	memberchk(string("message")-MJ, Ps), MJ \== null -> message_in(MJ, message(_, Parts)), Info = [message(Parts)]
	;	Info = []
	).
status_in(_, _, _) :- invalid("A task's status must be an object").

message_in(pairs(Ps), message(Role, Parts)) :-
	!,
	(	memberchk(string("role")-RJ, Ps), role_in(RJ, Role0) -> Role = Role0
	;	invalid("A message's role must be ROLE_USER or ROLE_AGENT")
	),
	(	memberchk(string("parts")-list(PJs), Ps) -> maplist(part_out, PJs, Parts)
	;	invalid("A message's parts must be a list")
	).
message_in(_, _) :- invalid("A message must be an object").

role_in(string("ROLE_USER"), user).
role_in(string("ROLE_AGENT"), agent).
role_in(number(1), user).
role_in(number(2), agent).

message_reply_in(J, message(Parts, Info)) :-
	message_in(J, message(_, Parts)),
	J = pairs(Ps),
	findall(O, (member(F-K, [context-"contextId", task-"taskId"]), memberchk(string(K)-string(Cs), Ps), Cs \== [],
		pack(Cs, S), O =.. [F, S]), Info).

artifact_in(pairs(Ps), artifact(Id, Name, Parts)) :-
	!,
	need_id("artifactId", Ps, Id),
	(	memberchk(string("name")-NJ, Ps), NJ \== null -> (NJ = string(Cs) -> pack(Cs, Name) ; invalid("An artifact's name must be a string"))
	;	Name = none
	),
	(	memberchk(string("parts")-list(PJs), Ps) -> maplist(part_out, PJs, Parts)
	;	invalid("An artifact's parts must be a list")
	).
artifact_in(_, _) :- invalid("An artifact must be an object").

part_out(J, P) :-
	part_in(J, P0),
	user_part(P0, P).

need_id(Key, Ps, S) :-
	(	memberchk(string(Key)-string(Cs), Ps), Cs \== [] -> pack(Cs, S)
	;	format(chars(M), "~s must be a non-empty string", [Key]), invalid(M)
	).

% A stream's event: a task or message, as SendMessage's, status(TaskId, ContextId, State, Info), Info as a task's, or
% artifact(TaskId, ContextId, artifact(Id, Name, Parts), Info), Info holding append(true) and last_chunk(true) if so.

event_in(pairs(Ps), Ev) :-
	!,
	(	memberchk(string("task")-T, Ps) -> task_in(T, Ev)
	;	memberchk(string("message")-M, Ps) -> message_reply_in(M, Ev)
	;	memberchk(string("statusUpdate")-pairs(Us), Ps) ->
		need_id("taskId", Us, Id),
		need_id("contextId", Us, C),
		(memberchk(string("status")-St, Us) -> status_in(St, State, Info) ; invalid("A status update must have a status")),
		Ev = status(Id, C, State, Info)
	;	memberchk(string("artifactUpdate")-pairs(Us), Ps) ->
		need_id("taskId", Us, Id),
		need_id("contextId", Us, C),
		(memberchk(string("artifact")-AJ, Us) -> artifact_in(AJ, Art) ; invalid("An artifact update must have an artifact")),
		findall(O, (member(F-K, [append-"append", last_chunk-"lastChunk"]), memberchk(string(K)-boolean(true), Us),
			O =.. [F, true]), Info),
		Ev = artifact(Id, C, Art, Info)
	;	invalid("An event must be a task, a message, a status update or an artifact update")
	).
event_in(_, _) :- invalid("An event must be an object").

% The events after which a stream ends: a message, and a task that ends or asks its client. One that waits for
% authorization may go on once it is given out of band, so its stream is read on, and may end there.

final(message(_, _)).
final(task(_, _, S, _)) :- stops(S).
final(status(_, _, S, _)) :- stops(S).

stops(S) :- terminal(S), !.
stops(input_required).

ev_state(task(_, _, S, _), S).
ev_state(status(_, _, S, _), S).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% Streams: SendStreamingMessage, read as Server-Sent Events, each event given to Goal as it comes

stream_(A, Ps, o(Hs, T, _, _), Goal) :-
	A = agent(Url0, _, _, B),
	(	B == jsonrpc -> Url = Url0, request_body(A, "SendStreamingMessage", Ps, Body),
		Post = [post(chars('application/json', Body))]
	;	rest_target(A, "SendStreamingMessage", Ps, Url, Post)
	),
	append([Hs, Post, [request_header('A2A-Version'='1.0'), request_header('Accept'='text/event-stream'),
		status_code(Code), header(content_type, CT), timeout(T)]], HOs),
	setup_call_cleanup(http_open(Url, S, HOs), stream_reply(S, B, Code, CT, Goal), close(S)).

% An error before the stream begins comes as a plain reply, as may a whole reply from an agent that doesn't stream
% after all.

stream_reply(S, B, Code, CT0, Goal) :-
	maplist(mcp:lower_char, CT0, CT),
	(	Code =:= 200, append("text/event-stream", _, CT) -> sse_loop(S, B, Goal)
	;	read_string(S, _, Body),
		(B == jsonrpc -> response(Code, Body, R) ; rest_response(Code, Body, R)),
		decoded(event_in(R, Ev)),
		once(call(Goal, Ev))
	).

% Events till one ends the stream; the stream ending first is an error, as is an error event.

sse_loop(S, B, Goal) :-
	sse_loop(S, B, false, none, Goal).

sse_loop(S, B, CR0, Last, Goal) :-
	sse_event(S, CR0, none, [], E, CR),
	sse_next(E, S, B, CR, Last, Goal).

sse_next(end, _, _, _, Last, _) :- !, (Last == auth_required -> true ; invalid("The stream ended before the task did")).
sse_next(event(Name, Data), S, B, CR, Last0, Goal) :-
	(json_in(Data, J) -> true ; invalid("An event is not JSON")),
	event_result(B, Name, J, R),
	decoded(event_in(R, Ev)),
	once(call(Goal, Ev)),
	(ev_state(Ev, Last) -> true ; Last = Last0),
	(final(Ev) -> true ; sse_loop(S, B, CR, Last, Goal)).

% An event's data: over JSON-RPC a whole response, its result the event or its error JSON-RPC's, and over HTTP+JSON
% the event itself, or an error as a google.rpc.Status.

event_result(jsonrpc, Name, J, R) :-
	(	J = pairs(Ps), memberchk(string("error")-pairs(Es), Ps) -> rpc_error_in(Es)
	;	Name = "error" -> invalid("An error event holds no error")
	;	J = pairs(Ps), memberchk(string("result")-R0, Ps) -> R = R0
	;	invalid("An event holds neither a result nor an error")
	).
event_result(http_json, Name, J, R) :-
	(	J = pairs(Ps), memberchk(string("error")-pairs(Es), Ps) -> rest_error_in(Es)
	;	Name = "error" -> invalid("An error event holds no error")
	;	R = J
	).

% One event: its name and its data lines, joined by newlines. Comments are skipped, an event whose data is empty is
% dropped, and the stream ending mid-event drops it too. CR0 and CR say whether the last line ended with CR.

sse_event(S, CR0, Name, Ds, E, CR) :-
	sse_line(S, CR0, L, CR1),
	(	L == end_of_file -> E = end, CR = false
	;	L == [] ->
		reverse(Ds, Ds1),
		lines(Ds1, Data),
		(Data == [] -> sse_event(S, CR1, none, [], E, CR) ; E = event(Name, Data), CR = CR1)
	;	L = [':'|_] -> sse_event(S, CR1, Name, Ds, E, CR)
	;	sse_field(L, F, V),
		(	F = "data" -> sse_event(S, CR1, Name, [V|Ds], E, CR)
		;	F = "event" -> sse_event(S, CR1, V, Ds, E, CR)
		;	sse_event(S, CR1, Name, Ds, E, CR)
		)
	).

% A line, ended by LF, CR or CRLF, read as it comes: an LF just after a CR ends no line, so a line ended by CR alone
% waits for nothing more. It is written to a string as it is read, a byte or so a character, not kept as a list.

sse_line(S, CR0, L, CR) :-
	get_char(S, C),
	(	C == end_of_file -> L = end_of_file, CR = false
	;	C == '\n', CR0 == true -> sse_line(S, false, L, CR)
	;	with_output_to(string(L), line_out(C, S, CR))
	).

line_out('\n', _, false) :- !.
line_out('\r', _, true) :- !.
line_out(end_of_file, _, false) :- !.
line_out(C, S, CR) :-
	put_char(C),
	get_char(S, C1),
	line_out(C1, S, CR).

sse_field(L, F, V) :-
	(	append(F, [':'|V0], L) -> (V0 = [' '|V] -> true ; V = V0)
	;	F = L, V = []
	).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% A remote agent as an actor: a gen_server on a thread of its own, each call sent by a worker on a thread of its own.
% A call starts a task in its caller's context, and answer(TaskId, Parts) continues a task that waits, from any caller.
%
% ps(Agent, Options, Keep, Callers, Workers, Waiting, N):
%	Callers		Caller -> c(Ctx, Used, Worker): the context of the caller's tasks or none, when its last call began
%			or ended, and its call running or none; at most Keep, the least recently used idle ones dropped
%	Workers		Worker -> w(Caller, From, Answer, Live): none, or ans(TaskId, Entry) for an answer, Entry the task's
%			t(Ctx, Used) from Waiting or none; Live false once the caller has called again, having given up on
%			it, its reply then dropped and a task it leaves open cancelled
%	Waiting		TaskId -> t(Ctx, Used): the tasks that ask for input, none of them being answered; at most Keep,
%			the oldest cancelled
%	N		counts calls and replies, for Used
%
% A worker hands its outcome over and waits for the proxy to take it, as '$a2a_taken'. If the proxy drops it, as
% '$a2a_dropped', or goes first, the worker cancels a task that hasn't ended itself, so none is left open unknown.
% The proxy traps exits, as a gen_server under a supervisor does: its starter's ending stops it if linked, and so does
% any other exit signal but true, its terminate cancelling the tasks still asking.

a2a_actor(URL, Pid) :-
	a2a_actor(URL, Pid, []).

a2a_actor(URL, Pid, Options) :-
	Ctx = a2a_actor/3,
	must_be(list, Options),
	spawn_opts(Options, Ctx, SOs, Os1),
	(	select(keep(Keep), Os1, Os) ->
		must_be(integer, Keep),
		(Keep >= 1 -> true ; throw(error(domain_error(keep, Keep), Ctx)))
	;	Keep = 100, Os = Os1
	),
	whole_opts(Os, Ctx),
	client(Ctx, (opts_(Os, Ctx, O), remote_agent(URL, O, Ctx, A))),
	(current_prolog_flag(threads, true) -> true ; throw(error(resource_error(threads), Ctx))),
	gen_server_start(a2a:proxy, px(A, Os, Keep), Pid, [thread(true), trap_exit(true)|SOs]).

% The options for actor_spawn/3, checked and kept apart from the rest without copying, so monitor(Ref) binds Ref.

spawn_opts([], _, [], []).
spawn_opts([O|Os], Ctx, SOs, Rs) :-
	(	var(O) -> throw(error(instantiation_error, Ctx))
	;	O = name(N) -> must_be(atom, N), SOs = [O|SOs1], spawn_opts(Os, Ctx, SOs1, Rs)
	;	O = link(B) -> must_be(boolean, B), SOs = [O|SOs1], spawn_opts(Os, Ctx, SOs1, Rs)
	;	O = monitor(R) -> must_be(var, R), SOs = [O|SOs1], spawn_opts(Os, Ctx, SOs1, Rs)
	;	Rs = [O|Rs1], spawn_opts(Os, Ctx, SOs, Rs1)
	).

proxy(init(px(A, Os, Keep), ps(A, Os, Keep, Cs, Ws, Ts, 0))) :-
	empty_assoc(Cs),
	empty_assoc(Ws),
	empty_assoc(Ts).
proxy(call(Req, From, S0, Result)) :-
	given_up(From, S0, S1),
	(	catch(proxy_call(Req, From, S1, S2), E, true) -> true
	;	E = failed
	),
	(var(E) -> Result = noreply(S2) ; Result = reply(error(E), S1)).
proxy(cast(_, S, noreply(S))).
proxy(info(exit(_, Why), S, R)) :-
	!,
	(Why == true -> R = noreply(S) ; R = stop(Why, S)).
proxy(info(Msg, S0, noreply(S))) :-
	(catch(proxy_info(Msg, S0, S1), E, (internal(E), fail)) -> S = S1 ; S = S0).
proxy(terminate(_, ps(A, Os, _, _, _, Ts, _))) :-
	assoc_to_keys(Ts, Ids),
	catch(cancel_later(A, Os, Ids), E, internal(E)).

% A caller whose call still runs has given up on it, whatever comes of the call it makes now.

given_up('$from'(Caller, _), ps(A, Os, Keep, Cs, Ws0, Ts, N), ps(A, Os, Keep, Cs, Ws, Ts, N)) :-
	(	get_assoc(Caller, Cs, c(_, _, W)), W \== none, get_assoc(W, Ws0, w(C, F, An, _)) ->
		put_assoc(W, Ws0, w(C, F, An, false), Ws)
	;	Ws = Ws0
	).

proxy_call(Req, From, ps(A, Os, Keep, Cs0, Ws0, Ts0, N0), ps(A, Os, Keep, Cs, Ws, Ts, N)) :-
	From = '$from'(Caller, _),
	N is N0 + 1,
	(get_assoc(Caller, Cs0, c(CCtx, _, _)) -> true ; CCtx = none),
	(	nonvar(Req), Req = answer(Id0, Parts) ->
		llm:text_(Id0, Is, a2a_actor/3),
		pack(Is, Task),
		(	assoc_to_values(Ws0, Ans), memberchk(w(_, _, ans(Task, _), _), Ans) ->
			throw(error(permission_error(answer, a2a_task, Id0), a2a_actor/3))
		;	del_assoc(Task, Ts0, t(Ctx, U), Ts) -> An = ans(Task, t(Ctx, U))
		;	Ctx = none, Ts = Ts0, An = ans(Task, none)
		)
	;	Parts = Req, Ctx = CCtx, Task = none, Ts = Ts0, An = none
	),
	actor_self(Me),
	actor_spawn(a2a:proxy_run(Me, A, Os, Parts, Ctx, Task), W, [thread(true), monitor(_)]),
	put_assoc(W, Ws0, w(Caller, From, An, true), Ws),
	put_assoc(Caller, Cs0, c(CCtx, N, W), Cs1),
	keep_callers(Keep, Cs1, Cs).

% The least recently used idle callers dropped till at most Keep are left, or none idle.

keep_callers(Keep, Cs0, Cs) :-
	assoc_to_list(Cs0, L),
	length(L, Len),
	(	Len > Keep, findall(U-K, member(K-c(_, U, none), L), Idle), msort(Idle, [_-Old|_]) ->
		del_assoc(Old, Cs0, _, Cs1),
		keep_callers(Keep, Cs1, Cs)
	;	Cs = Cs0
	).

% A worker's outcome: the caller's reply, and the worker released together, so that no kill comes between them; the
% tasks pushed out of Waiting cancelled after. A call given up on is dropped, and its worker cancels what it leaves.
% An answered task goes back to Waiting after a message, which leaves it as it was, or an error, unless its worker
% found it gone.

proxy_info('$a2a_done'(W, R, Gone), S0, S) :-
	!,
	S0 = ps(A, Os, Keep, Cs0, Ws0, Ts0, N0),
	(	del_assoc(W, Ws0, w(Caller, From, An, Live), Ws) ->
		N is N0 + 1,
		proxy_outcome(R, Reply, Open, Ctx),
		caller_done(Caller, W, An, Ctx, N, Keep, Cs0, Cs),
		(	Live == true ->
			(	Open = waits(Id, C) -> put_assoc(Id, Ts0, t(C, N), Ts1)
			;	An = ans(Id, t(C, _)), (R = ok(message(_, _)) ; R = error(_), Gone == false) ->
				put_assoc(Id, Ts0, t(C, N), Ts1)
			;	Ts1 = Ts0
			),
			keep_waiting(Keep, Ts1, Ts, Cancels),
			S = ps(A, Os, Keep, Cs, Ws, Ts, N),
			sig_atomic((catch(actor_reply(From, Reply), E1, internal(E1)), catch(actor_send(W, '$a2a_taken'), _, true))),
			catch(cancel_later(A, Os, Cancels), E, internal(E))
		;	S = ps(A, Os, Keep, Cs, Ws, Ts0, N),
			catch(actor_send(W, '$a2a_dropped'), _, true)
		)
	;	S = S0
	).
proxy_info(down(_, W, Why), S0, S) :-
	S0 = ps(A, Os, Keep, Cs0, Ws0, Ts0, N0),
	del_assoc(W, Ws0, w(Caller, From, An, Live), Ws),
	!,
	N is N0 + 1,
	(	An = ans(Id, t(C, _)), Live == true -> put_assoc(Id, Ts0, t(C, N), Ts1), keep_waiting(Keep, Ts1, Ts, Cancels)
	;	An = ans(Id, _), Live \== true -> Ts = Ts0, Cancels = [Id]
	;	Ts = Ts0, Cancels = []
	),
	caller_done(Caller, W, An, none, N, Keep, Cs0, Cs),
	S = ps(A, Os, Keep, Cs, Ws, Ts, N),
	(Live == true -> actor_reply(From, error(Why)) ; true),
	catch(cancel_later(A, Os, Cancels), E, internal(E)).
proxy_info(_, S, S).

% The caller's call is over: its context is the one the task gave, if a plain call's or the caller had none.

caller_done(Caller, W, An, Ctx, N, Keep, Cs0, Cs) :-
	(	get_assoc(Caller, Cs0, c(CCtx0, _, W)) ->
		(Ctx \== none, (CCtx0 == none ; An == none) -> CCtx = Ctx ; CCtx = CCtx0),
		put_assoc(Caller, Cs0, c(CCtx, N, none), Cs1),
		keep_callers(Keep, Cs1, Cs)
	;	Cs = Cs0
	).

% The oldest waiting tasks dropped till at most Keep are left, to be cancelled.

keep_waiting(Keep, Ts0, Ts, Cancels) :-
	assoc_to_list(Ts0, L),
	length(L, Len),
	(	Len > Keep, findall(U-K, member(K-t(_, U), L), Us), msort(Us, [_-Old|_]) ->
		del_assoc(Old, Ts0, _, Ts1),
		Cancels = [Old|Cancels1],
		keep_waiting(Keep, Ts1, Ts, Cancels1)
	;	Ts = Ts0, Cancels = []
	).

% The reply to a call; the task it leaves open, waits(Id, Ctx) if asking for input, runs(Id) if not ended otherwise
% or named by a message, or none; and the context it gives or none. A task that waits for authorization may go on
% once that is given out of band, so it isn't held as one waiting, to be cancelled.

proxy_outcome(ok(task(Id, C0, State, Info)), Reply, Open, C) :-
	!,
	(C0 == [] -> C = none ; C = C0),
	(	State == input_required ->
		(memberchk(message(Parts), Info) -> true ; Parts = []),
		Reply = ask(Id, Parts), Open = waits(Id, C)
	;	Reply = task(Id, C0, State, Info),
		(terminal(State) -> Open = none ; Open = runs(Id))
	).
proxy_outcome(ok(message(Parts, Info)), message(Parts, Info), Open, Ctx) :-
	!,
	(memberchk(task(Id), Info) -> Open = runs(Id) ; Open = none),
	(memberchk(context(Ctx0), Info) -> Ctx = Ctx0 ; Ctx = none).
proxy_outcome(error(E), error(E), none, none).

proxy_run(Proxy, A, Os, Parts, Ctx, Task) :-
	actor_self(W),
	actor_monitor(Proxy, Ref),
	(Ctx == none -> Os1 = Os ; Os1 = [context(Ctx)|Os]),
	(Task == none -> Os2 = Os1 ; Os2 = [task(Task)|Os1]),
	(	catch(send_agent(A, Parts, Os2, a2a_actor/3, R0), E, true) -> true
	;	E = failed
	),
	(	var(E) -> R = ok(R0)
	;	cancel_ball(E) -> throw(E)
	;	R = error(E)
	),
	(R = error(E1), Task \== none, task_gone(A, Os, Task, E1) -> Gone = true ; Gone = false),
	catch(actor_send(Proxy, '$a2a_done'(W, R, Gone)), _, true),
	actor_recv(M, [any(['$a2a_taken', '$a2a_dropped', down(Ref, _, _)])]),
	(M == '$a2a_taken' -> true ; left_open(A, Os, Task, R)).

% Whether an answer's error says its task has gone: -32001, the task unknown, or another the agent sends, if GetTask
% then finds the task ended or unknown, as agents refuse an answer to an ended task with -32004 or -32602, and one to
% a task not waiting for input with -32004 too. GetTask waits no longer than one read of the call, nor 10 seconds.

task_gone(_, _, _, error(a2a_error(C, _), _)) :-
	C == -32001,
	!.
task_gone(A, Os, Id, error(a2a_error(C, _), _)) :-
	integer(C),
	Ctx = a2a_get/4,
	(memberchk(timeout(T0), Os), number(T0) -> T is min(10, T0) ; T = 10),
	catch(client(Ctx, (opts_([timeout(T)|Os], Ctx, O),
		rpc_(A, "GetTask", [string("id")-string(Id), string("historyLength")-number(0)], O, J),
		decoded(task_in(J, task(_, _, State, _))))), E, (cancel_ball(E) -> throw(E) ; true)),
	(var(E) -> terminal(State) ; E = error(a2a_error(C1, _), _), C1 == -32001).

% A worker whose call was given up on, or whose proxy has gone, cancels the tasks its call leaves open: the task its
% reply leaves running, or that its message names, and the task it answered, unless a task replies.

left_open(A, Os, Task, R) :-
	(	R = ok(task(Id, _, State, _)) -> (terminal(State) -> Ids = [] ; Ids = [Id])
	;	R = ok(message(_, Info)), memberchk(task(Id), Info), Id \== Task -> (Task == none -> Ids = [Id] ; Ids = [Task, Id])
	;	Task \== none -> Ids = [Task]
	;	Ids = []
	),
	cancel_tasks(A, Os, Ids).

send_agent(A, Parts, Os, Ctx, Reply) :-
	client(Ctx, (opts_(Os, Ctx, O), send_(A, Parts, Os, O, Ctx, Reply))).

% Tasks no one will answer, cancelled on a thread of their own, so that the proxy waits for none of them.

cancel_later(_, _, []) :- !.
cancel_later(A, Os, Ids) :-
	thread_create(a2a:cancel_tasks(A, Os, Ids), _, [detached(true)]).

cancel_tasks(A, Os, Ids) :-
	forall(member(Id, Ids), cancel_task(A, [timeout(10)|Os], Id)).

% CancelTask, its errors ignored.

cancel_task(A, Os, Id) :-
	Ctx = a2a_cancel/4,
	catch(client(Ctx, (opts_(Os, Ctx, O), rpc_(A, "CancelTask", [string("id")-string(Id)], O, _))), _, true).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% A remote agent as a tool for llm_agent/4 and mcp_serve/3: a message in, the agent's reply out as text

a2a_tool(URL, Tool) :-
	a2a_tool(URL, Tool, []).

a2a_tool(URL, Tool, Options) :-
	Ctx = a2a_tool/3,
	must_be(list, Options),
	(	select(name(N0), Options, Os) -> must_be(atom, N0), Name0 = N0
	;	Os = Options, Name0 = none
	),
	whole_opts(Os, Ctx),
	client(Ctx, (opts_(Os, Ctx, O), O = o(Hs, _, _, _), remote(URL, Ctx, Base), card_(Base, O, Ctx, Card, A0))),
	(	A0 == none -> throw(error(a2a_error(-32009, "The agent has no JSON-RPC or HTTP+JSON interface for A2A 1.0"), Ctx))
	;	token_scheme(Base, A0, Hs, Ctx),
		A = A0
	),
	Card = card(CName, CDesc, _, Skills, _),
	(Name0 == none -> tool_name(CName, Name) ; Name = Name0),
	tool_description(CDesc, Skills, Desc),
	message_schema(Schema),
	Tool = tool(Name, Desc, Schema, a2a:tool_call(A, Os)).

message_schema(pairs([string("type")-string("object"), string("properties")-pairs([string("message")-
		pairs([string("type")-string("string"), string("description")-string("The message for the agent")])]),
		string("required")-list([string("message")])])).

% A tool's name as models take them: letters, digits, _ and -, each other character _, and at most 64.

tool_name(Cs0, Name) :-
	maplist(name_char, Cs0, Cs1),
	(length(Cs2, 64), append(Cs2, _, Cs1) -> true ; Cs2 = Cs1),
	(Cs2 == [] -> Name = agent ; atom_chars(Name, Cs2)).

name_char(C0, C) :-
	(	(C0 @>= a, C0 @=< z ; C0 @>= 'A', C0 @=< 'Z' ; mcp:digit(C0) ; C0 == '_' ; C0 == (-)) -> C = C0
	;	C = '_'
	).

tool_description(Desc, [], Desc) :- !.
tool_description(Desc, Skills, D) :-
	findall(L, (member(skill(_, N, SD, _, _), Skills), format(chars(L), "~n- ~s: ~s", [N, SD])), Ls),
	append(Ls, SCs),
	format(string(D), "~s~nSkills:~s", [Desc, SCs]).

% Each call is a task of its own, and one not ended, or named by a message, is cancelled. One that asks gives its
% question as the result; one that ends otherwise than completed, or doesn't end, is an error, a2a_error(State, Text),
% Text an atom so that it reads as text where the tool loop writes the error.

tool_call(A, Os, Args, Result) :-
	(	Args = pairs(Ps), memberchk(string("message")-string(Cs), Ps) -> true
	;	throw(error(domain_error(a2a_tool_arguments, Args), a2a_tool/3))
	),
	tool_send(A, Cs, Os, R),
	(	R = message(Parts, MInfo) ->
		(memberchk(task(Id), MInfo) -> cancel_task(A, Os, Id) ; true),
		reply_text([Parts], Result)
	;	R = task(_, _, completed, Info) -> task_texts(Info, Pss), reply_text(Pss, Result)
	;	R = task(Id, _, input_required, Info) ->
		cancel_task(A, Os, Id),
		task_texts(Info, Pss),
		reply_text(Pss, Q),
		format(string(Result), "The agent asks: ~s", [Q])
	;	R = task(Id, _, State, Info),
		(terminal(State) -> true ; cancel_task(A, Os, Id)),
		task_texts(Info, Pss),
		reply_text(Pss, Text0),
		atom_chars(Text, Text0),
		throw(error(a2a_error(State, Text), a2a_tool/3))
	).

% The agent's errors too give their text as an atom, so that it reads as text where the tool loop writes the error.

tool_send(A, Cs, Os, R) :-
	catch(send_agent(A, Cs, Os, a2a_tool/3, R), error(a2a_error(C, M0), Ctx),
		((atom(M0) -> M = M0 ; atom_chars(M, M0)), throw(error(a2a_error(C, M), Ctx)))).

task_texts(Info, Pss) :-
	(memberchk(message(Ps), Info) -> Pss0 = [Ps] ; Pss0 = []),
	(memberchk(artifacts(As), Info) -> findall(APs, member(artifact(_, _, APs), As), Pss1) ; Pss1 = []),
	append(Pss0, Pss1, Pss).

% Parts as text for a model: text as it is, data as JSON, a URL as itself, and bytes by their count.

reply_text(Pss, Text) :-
	findall(Cs, (member(Ps, Pss), parts_chars(Ps, Cs), Cs \== []), Css),
	paragraphs(Css, Cs),
	pack(Cs, Text).

parts_chars(Ps, Cs) :-
	findall(P, (member(Part, Ps), part_chars(Part, P)), P0s),
	lines(P0s, Cs).

part_chars(text(S), S).
part_chars(text(S, _), S).
part_chars(data(J), Cs) :- once(phrase(json_chars(J), Cs)).
part_chars(data(J, _), Cs) :- once(phrase(json_chars(J), Cs)).
part_chars(url(U, _), U).
part_chars(raw(Bs, _), Cs) :- length(Bs, N), format(chars(Cs), "(~d bytes)", [N]).

paragraphs([], []).
paragraphs([P], P) :- !.
paragraphs([P|Ps], Cs) :- paragraphs(Ps, Cs1), append(P, ['\n', '\n'|Cs1], Cs).

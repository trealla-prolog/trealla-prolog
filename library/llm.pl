:- module(llm, [
	llm_ask/2,
	llm_ask/3,
	llm_chat/3,
	llm_agent/4,
	llm_complete/3,
	llm_json/4,
	llm_embedding/3,
	llm_models/2,
	llm_set_options/1
	]).

% Large language models over the OpenAI-style HTTP API that llama.cpp's llama-server, Ollama,
% LM Studio, vLLM and hosted services serve
%
% MACOS: brew install llama.cpp; llama-server -m model.gguf
%	(or brew install ollama; ollama serve, with base_url('http://127.0.0.1:11434/v1'))
%
%	?- llm_ask("Name three primes.", Reply).
%	Reply = "2, 3 and 5." .
%
%	?- llm_chat([system-"Answer in one word.", user-"Capital of France?"], Reply, [temperature(0)]).
%
% Text is atoms, strings or chars, and replies are strings. Options, which llm_set_options/1 sets
% defaults for:
%
%	base_url(URL)		'http://127.0.0.1:8080/v1', llama-server's, unless LLM_BASE_URL says
%	api_key(Key)		sent as a bearer token; LLM_API_KEY if set
%	model(Name)			which model, for a server with several
%	temperature(T), top_p(P), max_tokens(N), seed(N), stop(Strings)
%	json_schema(Schema)	the reply must match Schema, given as JSON text or a json_chars//1 term
%	grammar(GBNF)		the reply must match a GBNF grammar (llama-server only)
%	timeout(Seconds)	on reads, 300 by default
%	response(-JSON)		the whole reply, as a json_chars//1 term
%	tools(Tools)		tools the model may call, each tool(Name, Description, Schema, Goal), Schema
%						the JSON schema of its arguments as for json_schema/1
%
% A reply that isn't 2xx raises llm_error(Status, Message).
%
% With tools(Tools), llm_chat/3's reply is text or tool_calls(Calls), each call(Id, Name, Args), Args a
% json_chars//1 term; assistant-tool_calls(Calls) and tool(Id)-Result are messages too. llm_agent/4 runs the
% calls and asks again until the reply is text:
%
%	?- llm_agent([user-"Weather in Paris?"], [tool(weather, "Weather in a city",
%		'{"type":"object","properties":{"city":{"type":"string"}},"required":["city"]}', weather)], Reply, []).
%
% It calls call(Goal, Args, Result) for each, in order, Result being text or a json_chars//1 term for the
% model. Args not fitting the schema's types, required properties, enums and items, an unknown tool, and a
% tool that fails, raises an error or gives any other Result go back to the model as errors. Its options are
% llm_chat/3's and max_steps(N), the most requests, 10 by default, after which it raises llm_error(max_steps, N),
% and messages(-All), the whole conversation ending in assistant-Reply. Goal runs in user unless qualified, or
% Tools given as Module:Tools. The server must take tool calls: llama-server does by default (--jinja),
% as do Ollama, LM Studio and hosted services, and vLLM needs --enable-auto-tool-choice and a --tool-call-parser.

:- use_module(library(lists)).
:- use_module(library(json)).
:- use_module(library(http/http_client)).

:- dynamic(default_/1).

llm_set_options(Options) :-
	must_be_(list, Options, llm_set_options/1),
	forall(member(O, Options),
		(	must_be_(compound, O, llm_set_options/1),
			functor(O, N, A),
			functor(Old, N, A),
			retractall(default_(Old)),
			assertz(default_(O))
		)).

option_(O, Os) :- memberchk(O, Os), !.
option_(O, _) :- default_(O), !.

base_url_(Os, URL) :-
	(	option_(base_url(U), Os) -> true
	;	getenv('LLM_BASE_URL', U) -> true
	;	U = 'http://127.0.0.1:8080/v1'
	),
	text_chars_(U, Cs0),
	(	append(Cs, [/], Cs0) -> true ; Cs = Cs0 ),
	atom_chars(URL, Cs).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%

% One user message

llm_ask(Prompt, Reply) :-
	llm_ask(Prompt, Reply, []).

llm_ask(Prompt, Reply, Options) :-
	llm_chat_([user-Prompt], Reply, Options, llm_ask/3).

% Messages are Role-Content, Role system, user or assistant

llm_chat(Messages, Reply, Options) :-
	llm_chat_(Messages, Reply, Options, llm_chat/3).

llm_chat_(Messages, Reply, Options, Ctx) :-
	must_be_(list, Messages, Ctx),
	must_be_(list, Options, Ctx),
	maplist(message_(Ctx), Messages, Ms),
	sampling_(Options, Ctx, Fields),
	request_('/chat/completions', [string("messages")-list(Ms)|Fields], Options, Ctx, R),
	(	path_(R, [choices, 0, message], M), reply_(M, Reply0) -> Reply = Reply0
	;	throw(error(llm_error(reply, R), Ctx))
	).

reply_(M, tool_calls(Calls)) :-
	path_(M, [tool_calls], list([C|Cs])), !,
	numlist_(0, [C|Cs], Is),
	maplist(tool_call_, Is, [C|Cs], Calls).
reply_(M, Reply) :-
	path_(M, [content], string(Cs)),
	chars_string_(Cs, Reply).

% A call's arguments come as JSON text, or as an object from some servers, and text that isn't JSON is kept
% as string(Text); a call without an id is given its place

tool_call_(I, C, call(Id, Name, Args)) :-
	path_(C, [function, name], string(Ns)),
	atom_chars(Name, Ns),
	(	path_(C, [id], string(Is)) -> true
	;	number_chars(I, Ds), append("call_", Ds, Is)
	),
	chars_string_(Is, Id),
	(	path_(C, [function, arguments], A) -> true ; A = string([]) ),
	(	A = string(As) -> arguments_(As, Args)
	;	Args = A
	).

arguments_(As, Args) :-
	(	blank_(As) -> Args = pairs([])
	;	catch(phrase(json_chars(J), As), _, fail) -> Args = J
	;	Args = string(As)
	).

blank_(Cs) :- \+ (member(C, Cs), \+ memberchk(C, [' ', '\t', '\n', '\r'])).

numlist_(_, [], []).
numlist_(I, [_|Xs], [I|Is]) :- I1 is I + 1, numlist_(I1, Xs, Is).

message_(Ctx, M, pairs(Fs)) :-
	(	nonvar(M), M = Role-Content -> true
	;	throw(error(type_error(role_content, M), Ctx))
	),
	(	nonvar(Role), Role = tool(Id)
	->	text_(Id, Is, Ctx),
		text_(Content, Cs, Ctx),
		Fs = [string("role")-string("tool"), string("tool_call_id")-string(Is), string("content")-string(Cs)]
	;	must_be_(atom, Role, Ctx),
		(	memberchk(Role, [system, user, assistant, developer, tool]) -> true
		;	throw(error(domain_error(role, Role), Ctx))
		),
		atom_chars(Role, Rs),
		(	Role == assistant, nonvar(Content), Content = tool_calls(Calls)
		->	must_be_(list, Calls, Ctx),
			maplist(call_out_(Ctx), Calls, Js),
			Fs = [string("role")-string(Rs), string("content")-null, string("tool_calls")-list(Js)]
		;	text_(Content, Cs, Ctx),
			Fs = [string("role")-string(Rs), string("content")-string(Cs)]
		)
	).

call_out_(Ctx, C, pairs([string("id")-string(Is), string("type")-string("function"),
		string("function")-pairs([string("name")-string(Ns), string("arguments")-string(As)])])) :-
	(	nonvar(C), C = call(Id, Name, Args) -> true
	;	throw(error(type_error(tool_call, C), Ctx))
	),
	text_(Id, Is, Ctx),
	text_(Name, Ns, Ctx),
	(	nonvar(Args), Args = string(As0) -> As = As0
	;	json_text_(Args, As, Ctx)
	).

json_text_(J, Cs, Ctx) :-
	(	nonvar(J), json_value_(J), catch(phrase(json_chars(J), Cs0), _, fail) -> Cs = Cs0
	;	throw(error(type_error(json, J), Ctx))
	).

json_value_(pairs(_)).
json_value_(list(_)).
json_value_(string(_)).
json_value_(number(_)).
json_value_(boolean(_)).
json_value_(null).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% Tools

% Ask, run the tools the model calls and ask again, until the reply is text

llm_agent(Messages, MTools, Reply, Options) :-
	Ctx = llm_agent/4,
	strip_module(MTools, M0, Tools),
	(	atom(M0) -> M = M0 ; M = user ),
	must_be_(list, Messages, Ctx),
	must_be_(list, Options, Ctx),
	tools_(Tools, Ctx, _),
	(	memberchk(max_steps(N), Options) -> must_be_(integer, N, Ctx) ; N = 10 ),
	findall(O, (member(O, Options), \+ agent_option_(O)), Os),
	agent_(Messages, M, Tools, 1, N, Os, Ctx, Reply, All, R),
	(	memberchk(messages(All0), Options) -> All0 = All ; true ),
	(	memberchk(response(R0), Options) -> R0 = R ; true ).

agent_option_(max_steps(_)).
agent_option_(messages(_)).
agent_option_(response(_)).
agent_option_(tools(_)).

agent_(Ms, M, Tools, Step, N, Os, Ctx, Reply, All, R) :-
	(	Step > N -> throw(error(llm_error(max_steps, N), Ctx)) ; true ),
	llm_chat_(Ms, Reply0, [tools(Tools), response(R0)|Os], Ctx),
	(	Reply0 = tool_calls(Calls)
	->	maplist(run_call_(M, Tools, Ctx), Calls, Results),
		append(Ms, [assistant-Reply0|Results], Ms1),
		Step1 is Step + 1,
		agent_(Ms1, M, Tools, Step1, N, Os, Ctx, Reply, All, R)
	;	Reply = Reply0,
		R = R0,
		append(Ms, [assistant-Reply], All)
	).

% The model never writes a goal: it names a tool, and only that tool's Goal runs

run_call_(M, Tools, Ctx, call(Id, Name, Args), tool(Id)-Content) :-
	tool_run_(M, Tools, Ctx, Name, Args, _, Content).

% tool_run_(+M, +Tools, +Ctx, +Name, +Args, -Status, -Content), shared with library(mcp): Status is ok(Result), or
% no_tool, bad_args, failed, no_result or error(E), and Content the text for the model, an error's beginning Error:.

tool_run_(M, Tools, Ctx, Name, Args, Status, Content) :-
	(	atom_chars(Name, Ns), member(tool(T, _, Schema, Goal), Tools), atom_chars(T, Ns)
	->	schema_(Schema, S, Ctx),
		findall(E, schema_error_(S, Args, [], E), Es),
		(	Es \== []
		->	Status = bad_args,
			errors_text_(Es, Content)
		;	strip_module(Goal, GM0, G),
			(	atom(GM0) -> GM = GM0 ; GM = M ),
			catch(call(GM:G, Args, Result), error(Err, _), true)
		->	(	nonvar(Err) -> Status = error(Err), format(string(Content), "Error: ~q", [Err])
			;	var(Result) -> Status = no_result, Content = "Error: the tool gave no result"
			;	catch(result_text_(Result, Cs, Ctx), error(RErr, _), true),
				(	var(RErr) -> Status = ok(Result), chars_string_(Cs, Content)
				;	Status = error(RErr), format(string(Content), "Error: ~q", [RErr])
				)
			)
		;	Status = failed,
			Content = "Error: the tool failed"
		)
	;	Status = no_tool,
		format(string(Content), "Error: there is no tool named ~q", [Name])
	).

result_text_(R, Cs, Ctx) :-
	(	json_value_(R) -> json_text_(R, Cs, Ctx)
	;	number(R) -> number_chars(R, Cs)
	;	text_chars_(R, Cs) -> true
	;	throw(error(type_error(tool_result, R), Ctx))
	).

% Each tool checked, and the request's tools field

tools_(Tools, Ctx, list(Js)) :-
	must_be_(list, Tools, Ctx),
	maplist(tool_(Ctx), Tools, Js).

tool_(Ctx, T, pairs([string("type")-string("function"), string("function")-pairs([string("name")-string(Ns),
		string("description")-string(Ds), string("parameters")-S])])) :-
	(	nonvar(T), T = tool(Name, Desc, Schema, _) -> true
	;	throw(error(type_error(tool, T), Ctx))
	),
	must_be_(atom, Name, Ctx),
	atom_chars(Name, Ns),
	text_(Desc, Ds, Ctx),
	schema_(Schema, S, Ctx).

% The ways a value doesn't fit a schema, in a subset of JSON Schema: type, enum, required, properties, items

schema_error_(pairs(S), V, Path, E) :-
	(	memberchk(string("type")-T, S), \+ type_fits_(T, V)
	->	E = type(Path, T)
	;	memberchk(string("enum")-list(Vs), S), \+ memberchk(V, Vs)
	->	E = enum(Path)
	;	V = pairs(Ps)
	->	(	memberchk(string("required")-list(Rs), S), member(string(K), Rs), \+ memberchk(string(K)-_, Ps),
			E = required([K|Path])
		;	memberchk(string("properties")-pairs(Props), S), member(string(K)-X, Ps),
			memberchk(string(K)-PS, Props), schema_error_(PS, X, [K|Path], E)
		)
	;	V = list(Xs), memberchk(string("items")-IS, S),
		numlist_(0, Xs, Is), pairs_(Is, Xs, IXs), member(I-X, IXs), schema_error_(IS, X, [I|Path], E)
	).

pairs_([], [], []).
pairs_([I|Is], [X|Xs], [I-X|Ps]) :- pairs_(Is, Xs, Ps).

type_fits_(list(Ts), V) :- !, member(T, Ts), type_fits_(T, V), !.
type_fits_(string(T), V) :- type_fits__(T, V).

type_fits__("string", string(_)) :- !.
type_fits__("integer", number(N)) :- !, (integer(N) -> true ; float(N), N =:= truncate(N)).
type_fits__("number", number(_)) :- !.
type_fits__("boolean", boolean(_)) :- !.
type_fits__("null", null) :- !.
type_fits__("array", list(_)) :- !.
type_fits__("object", pairs(_)) :- !.
type_fits__(T, _) :- \+ memberchk(T, ["string", "integer", "number", "boolean", "null", "array", "object"]).

errors_text_(Es, Content) :-
	maplist(error_text_, Es, Ts),
	atomic_list_concat(Ts, '; ', A),
	format(string(Content), "Error: the arguments don't fit the tool's schema: ~w", [A]).

error_text_(type(P, T), S) :- path_text_(P, Ps), type_text_(T, Ts), format(atom(S), "~w: expected ~w", [Ps, Ts]).
error_text_(enum(P), S) :- path_text_(P, Ps), format(atom(S), "~w: not one of the allowed values", [Ps]).
error_text_(required(P), S) :- path_text_(P, Ps), format(atom(S), "~w: missing", [Ps]).

path_text_([], arguments) :- !.
path_text_(P, T) :-
	reverse(P, Ks),
	foldl_(Ks, '', T).

foldl_([], T, T).
foldl_([K|Ks], A0, T) :-
	(	integer(K) -> format(atom(A), "~w[~w]", [A0, K])
	;	A0 == '' -> format(atom(A), "~s", [K])
	;	format(atom(A), "~w.~s", [A0, K])
	),
	foldl_(Ks, A, T).

type_text_(string(Cs), A) :- !, atom_chars(A, Cs).
type_text_(list(Ts), A) :- !, findall(T, (member(string(Cs), Ts), atom_chars(T, Cs)), As), atomic_list_concat(As, ' or ', A).
type_text_(_, 'a valid type').

% Text going on from Prompt, for a model without a chat template

llm_complete(Prompt, Text, Options) :-
	Ctx = llm_complete/3,
	must_be_(list, Options, Ctx),
	text_(Prompt, Ps, Ctx),
	sampling_(Options, Ctx, Fields),
	request_('/completions', [string("prompt")-string(Ps)|Fields], Options, Ctx, R),
	(	path_(R, [choices, 0, text], string(Cs)) -> true
	;	throw(error(llm_error(reply, R), Ctx))
	),
	chars_string_(Cs, Text).

% A reply to Prompt matching a JSON schema, read as a json_chars//1 term

llm_json(Prompt, Schema, JSON, Options) :-
	Ctx = llm_json/4,
	must_be_(list, Options, Ctx),
	llm_chat_([user-Prompt], Reply, [json_schema(Schema)|Options], Ctx),
	(	catch(phrase(json_chars(JSON0), Reply), _, fail) -> JSON = JSON0
	;	throw(error(llm_error(not_json, Reply), Ctx))
	).

% Vector, a list of floats, embedding Text; the server needs its embeddings turned on, as
% llama-server's --embeddings does

llm_embedding(Text, Vector, Options) :-
	Ctx = llm_embedding/3,
	must_be_(list, Options, Ctx),
	text_(Text, Cs, Ctx),
	model_field_(Options, Ctx, Fs),
	request_('/embeddings', [string("input")-string(Cs)|Fs], Options, Ctx, R),
	(	path_(R, [data, 0, embedding], list(Ns)) -> true
	;	throw(error(llm_error(reply, R), Ctx))
	),
	maplist(number_float_, Ns, Vector).

number_float_(number(N), F) :- F is float(N).

% The ids of the models the server offers

llm_models(Names, Options) :-
	Ctx = llm_models/2,
	must_be_(list, Options, Ctx),
	request_('/models', get, Options, Ctx, R),
	(	path_(R, [data], list(Ds)) -> true
	;	throw(error(llm_error(reply, R), Ctx))
	),
	findall(N, (member(D, Ds), path_(D, [id], string(Cs)), atom_chars(N, Cs)), Names).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%
% Requests

% The request fields the options give, after the model

sampling_(Os, Ctx, Fields) :-
	model_field_(Os, Ctx, F0),
	findall(F, (sampling_option_(Name, Key, Type), O =.. [Name, V], option_(O, Os), field_(Type, Key, V, F, Ctx)), F1),
	(	option_(json_schema(S), Os)
	->	schema_(S, ST, Ctx),
		F2 = [string("response_format")-pairs([string("type")-string("json_schema"),
			string("json_schema")-pairs([string("name")-string("reply"), string("strict")-boolean(true),
				string("schema")-ST])])]
	;	F2 = []
	),
	(	option_(grammar(G), Os) -> text_(G, Gs, Ctx), F3 = [string("grammar")-string(Gs)]
	;	F3 = []
	),
	(	option_(tools(MTs), Os) -> strip_module(MTs, _, Ts), tools_(Ts, Ctx, J), F4 = [string("tools")-J]
	;	F4 = []
	),
	append([F0, F1, F2, F3, F4], Fields).

model_field_(Os, Ctx, F) :-
	(	option_(model(M), Os) -> text_(M, Ms, Ctx), F = [string("model")-string(Ms)]
	;	F = []
	).

sampling_option_(temperature, "temperature", number).
sampling_option_(top_p, "top_p", number).
sampling_option_(max_tokens, "max_tokens", integer).
sampling_option_(seed, "seed", integer).
sampling_option_(stop, "stop", texts).

field_(number, K, V, string(K)-number(V), Ctx) :- must_be_(number, V, Ctx).
field_(integer, K, V, string(K)-number(V), Ctx) :- must_be_(integer, V, Ctx).
field_(texts, K, V, string(K)-list(Ss), Ctx) :-
	must_be_(list, V, Ctx),
	findall(string(Cs), (member(T, V), text_(T, Cs, Ctx)), Ss).

% A schema as JSON text or as a json_chars//1 term

schema_(S, T, Ctx) :-
	(	var(S) -> throw(error(instantiation_error, Ctx))
	;	json_term_(S) -> T = S
	;	text_(S, Cs, Ctx), catch(phrase(json_chars(T0), Cs), _, fail) -> T = T0
	;	throw(error(domain_error(json_schema, S), Ctx))
	).

json_term_(pairs(_)).
json_term_(list(_)).
json_term_(boolean(_)).

% R, the reply to a GET (Body get) or a POST of the pairs in Body, as a json_chars//1 term

request_(Path, Body, Os, Ctx, R) :-
	base_url_(Os, Base),
	atom_concat(Base, Path, URL),
	(	option_(timeout(T), Os) -> true ; T = 300 ),
	headers_(Os, Hs),
	(	Body == get -> Post = []
	;	phrase(json_chars(pairs(Body)), Js),
		Post = [post(chars('application/json', Js))]
	),
	append([Post, Hs, [timeout(T), status_code(Code), to(chars)]], HOs),
	http_get(URL, Reply, HOs),
	(	between(200, 299, Code) -> true
	;	error_message_(Reply, Msg),
		throw(error(llm_error(Code, Msg), Ctx))
	),
	(	catch(phrase(json_chars(R), Reply), _, fail) -> true
	;	chars_string_(Reply, S),
		throw(error(llm_error(not_json, S), Ctx))
	),
	(	memberchk(response(R0), Os) -> R0 = R ; true ).

headers_(Os, Hs) :-
	(	option_(api_key(K), Os) -> true
	;	getenv('LLM_API_KEY', K) -> true
	;	K = none
	),
	(	K == none -> Hs = []
	;	text_chars_(K, Ks),
		append("Bearer ", Ks, Bs),
		atom_chars(B, Bs),
		Hs = [request_header('Authorization'=B)]
	).

% The message of an OpenAI-style error reply, or its whole text

error_message_(Reply, Msg) :-
	(	catch(phrase(json_chars(J), Reply), _, fail),
		(	path_(J, [error, message], string(Cs)) -> true
		;	path_(J, [error], string(Cs))
		)
	->	true
	;	Cs = Reply
	),
	chars_string_(Cs, Msg).

% The value at a path of keys and list indexes in a json_chars//1 term

path_(J, [], J).
path_(pairs(Ps), [K|Ks], V) :-
	atom(K),
	atom_chars(K, Cs),
	memberchk(string(Cs)-J, Ps),
	path_(J, Ks, V).
path_(list(Ls), [I|Ks], V) :-
	integer(I),
	nth0(I, Ls, J),
	path_(J, Ks, V).

%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%%

text_(T, Cs, Ctx) :-
	(	var(T) -> throw(error(instantiation_error, Ctx))
	;	text_chars_(T, Cs) -> true
	;	throw(error(type_error(text, T), Ctx))
	).

% [] is "", as "" reads as []

text_chars_([], Cs) :- !, Cs = [].
text_chars_(T, Cs) :- atom(T), !, atom_chars(T, Cs).
text_chars_(T, Cs) :- '$string'(T), !, Cs = T.
text_chars_(T, Cs) :- is_list(T), maplist(char_atom_, T), Cs = T.

char_atom_(C) :- atom(C), atom_length(C, 1).

chars_string_(Cs, S) :- format(string(S), "~s", [Cs]).

must_be_(_, X, Ctx) :- var(X), !, throw(error(instantiation_error, Ctx)).
must_be_(integer, X, Ctx) :- !, (integer(X) -> true ; throw(error(type_error(integer, X), Ctx))).
must_be_(number, X, Ctx) :- !, (number(X) -> true ; throw(error(type_error(number, X), Ctx))).
must_be_(atom, X, Ctx) :- !, (atom(X) -> true ; throw(error(type_error(atom, X), Ctx))).
must_be_(compound, X, Ctx) :- !, (compound(X) -> true ; throw(error(type_error(compound, X), Ctx))).
must_be_(list, X, Ctx) :- (is_list(X) -> true ; throw(error(type_error(list, X), Ctx))).

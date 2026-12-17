% Tool predicates in a module of their own, named by M:Goal or by M:Tools.

:- module(remote, [ask_remote/2]).
:- use_module(library(llm)).

ask_remote(qualified, Reply) :-
	llm_agent([user-"Where?"], [tool(where, "Where it runs", '{"type":"object"}', remote:here)], Reply,
		[base_url('http://127.0.0.1:3446/v1')]).
ask_remote(list, Reply) :-
	llm_agent([user-"Where?"], remote:[tool(where, "Where it runs", '{"type":"object"}', here)], Reply,
		[base_url('http://127.0.0.1:3446/v1')]).

here(_, "in module remote").

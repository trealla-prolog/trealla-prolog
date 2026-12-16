% Members for tests/misc/a2a_member_tools.sh, on node A and its peers: each answers the model's arguments as Mode says.

:- use_module(library(actors)).
:- use_module(library(actors/webnodes)).
:- use_module(library(json)).
:- use_module(library(lists)).

:- dynamic(tcalled/2).

tworker(Name, Mode) :-
	actor_recv(M),
	(	M = '$call'(From, Args) -> tserve(Mode, Name, From, Args)
	;	M = leave(G, Who) -> actor_self(Me), pg_leave(G, Me), actor_send(Who, left(Name))
	;	true
	),
	tworker(Name, Mode).

tserve(ok, Name, From, Args) :- !,
	assertz(tcalled(Name, Args)),
	once(phrase(json_chars(Args), Cs)),
	format(string(S), "~w got ~s", [Name, Cs]),
	actor_reply(From, S).
tserve(busy, Name, From, _) :- !, assertz(tcalled(Name, busy)), actor_reply(From, error(busy)).
tserve(error, _, From, _) :- !, actor_reply(From, error(full)).
tserve(crash, _, _, _) :- !, throw(crashed).
tserve(silent, _, _, _).

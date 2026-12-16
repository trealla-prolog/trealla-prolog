% Members for tests/misc/a2a_groups.sh, on node A and its peers: each answers a2a(Group, Parts, Info) as Mode says.

:- use_module(library(actors)).
:- use_module(library(lists)).

:- dynamic(called/1).

worker(Name, Mode) :-
	actor_recv(M),
	(M = '$call'(From, a2a(_, Parts, Info)) -> serve(Mode, Name, From, Parts, Info) ; true),
	worker(Name, Mode).

serve(ok, Name, From, Parts, Info) :- !, (Parts = [text(T)|_] -> true ; T = "?"), ok(T, Name, From, Info).
serve(count, Name, From, Parts, Info) :- !, assertz(called(Name)), serve(ok, Name, From, Parts, Info).
serve(busy, _, From, _, _) :- !, actor_reply(From, error(busy)).
serve(crash, Name, _, _, _) :- !, assertz(called(Name)), throw(crashed).
serve(signal, Name, _, _, _) :- !, a(A), actor_send('@'(test, A), called(Name)).
serve(silent, _, _, _, _) :- !.
serve(hold, Name, From, [text("quick")|_], Info) :- !, ok("quick", Name, From, Info).
serve(hold, _, From, _, _) :- From = '$from'(Pid, _), actor_spawn(holder(From, Pid), _, []).

ok("reject", _, From, _) :- !, actor_reply(From, reject("no thanks")).
ok("oops", _, From, _) :- !, actor_reply(From, error(oops)).
ok("foo", _, From, _) :- !, actor_reply(From, foo).
ok("info", _, From, Info) :- !, format(string(S), "~q", [Info]), actor_reply(From, reply(S)).
ok(T, Name, From, _) :- format(string(S), "~w: ~s", [Name, T]), actor_reply(From, reply(S)).

% Holds a call till released, watching the caller as a member doing long work would, so a cancel is seen.

holder(From, Pid) :-
	actor_monitor(Pid, Ref),
	actor_self(Me),
	actor_register(holder, Me),
	actor_recv(M),
	(	M == release -> actor_reply(From, reply("released"))
	;	M = down(Ref, _, Why) -> actor_send(test, holder_down(Why))
	;	true
	).

% The checker's node: an actor registered as checker, which holds a writer's notice up to the plan. A grammar, a
% DCG, parses the notice, and the checker compares what it says with the task: the days, the length, and that it
% names the job. A language model often gets one of those wrong, and the reason goes back to the writer.

:- module(checker, [start/2, check/3]).
:- use_module(library(actors)).
:- use_module(library(actors/webnodes)).
:- use_module(library(lists)).

start(Name, Cookie) :-
	node_start([name(Name), cookie(Cookie)]),
	actor_spawn(serve, _, [name(checker), thread(true)]),
	forever.

forever :- actor_recv(_), forever.

serve :-
	actor_recv(Msg),
	(	Msg = '$call'(From, check(Text, Task)) -> check(Text, Task, Verdict), actor_reply(From, Verdict)
	;	true
	),
	serve.

% check(+Text, +notice(Start, End, Key), -Verdict): ok, or rejected(Why), Why a string for the writer.

check(Text, notice(S, E, Key), Verdict) :-
	( atom(Text) -> atom_chars(Text, Cs) ; string_chars(Text, Cs) ),
	(	phrase(notice(S1, E1, Words), Cs)
	->	length(Words, N),
		(	S1-E1 \== S-E -> days(S1, E1, Said), days(S, E, Plan), format(string(Why), "it says ~s, the plan has ~s", [Said, Plan])
		;	N > 14 -> format(string(Why), "it has ~d words after the days, and 14 is the most", [N])
		;	\+ mentions(Words, Key) -> format(string(Why), "it doesn't say what the job is (~w)", [Key])
		;	true
		)
	;	days(S, E, Plan),
		format(string(Why), "it must be one sentence of words that starts \"~s:\" and ends with a full stop", [Plan])
	),
	( var(Why) -> Verdict = ok ; Verdict = rejected(Why) ).

days(D, D, Text) :- !, format(string(Text), "Day ~d", [D]).
days(S, E, Text) :- format(string(Text), "Days ~d-~d", [S, E]).

mentions(Words, Key) :-
	atom_chars(Key, Ks),
	member(W, Words),
	atom_chars(W, Cs),
	append(Ks, _, Cs),
	!.

% A notice: "Day 4: ..." or "Days 4-6: ...", then words, with a comma after any of them, and a full stop.

notice(S, E, Words) --> days(S, E), [':', ' '], words(Words), ['.'].

days(D, D) --> ['D', a, y, ' '], number(D).
days(S, E) --> ['D', a, y, s, ' '], number(S), ['-'], number(E), { S < E }.

number(N) --> digit(D), digits(Ds), { number_chars(N, [D|Ds]) }.

digits([D|Ds]) --> digit(D), digits(Ds).
digits([]) --> [].

digit(D) --> [D], { char_type(D, decimal_digit) }.

words([W|Ws]) --> word(W), ( [','] ; [] ), more_words(Ws).

more_words(Ws) --> [' '], words(Ws).
more_words([]) --> [].

% A word, lower-cased: letters and digits, with an apostrophe or a hyphen inside, as in "don't" or "half-day".

word(W) --> wchar(C), word_rest(Cs), { atom_chars(W0, [C|Cs]), downcase_atom(W0, W) }.

word_rest([C|Cs]) --> wchar(C), word_rest(Cs).
word_rest(['\'', C|Cs]) --> ['\''], wchar(C), word_rest(Cs).
word_rest(['-', C|Cs]) --> ['-'], wchar(C), word_rest(Cs).
word_rest([]) --> [].

wchar(C) --> [C], { char_type(C, alphabetic) ; char_type(C, decimal_digit) }.

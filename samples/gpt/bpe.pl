% Byte pair encoding: learn merges from text, then replay them to tokenize.
:- use_module(library(lists)).
:- use_module(library(pairs)).
:- use_module(library(yall)).

% Pre-tokens as in GPT-2: a word keeps its leading space, anything else stands alone.
pretokens([T|Ts]) --> pretoken(T), !, pretokens(Ts).
pretokens([]) --> [].

pretoken([' ',C|Cs]) --> [' ', C], { word_char(C) }, !, word_chars(Cs).
pretoken([C|Cs]) --> [C], { word_char(C) }, !, word_chars(Cs).
pretoken([C]) --> [C].

word_chars([C|Cs]) --> [C], { word_char(C) }, !, word_chars(Cs).
word_chars([]) --> [].

word_char(C) :- ( char_type(C, alnum) -> true ; C == '_' ).

% Each distinct pre-token once, as Chars-Count, so a merge pass touches each word once.
word_counts(Text, Counts) :-
	phrase(pretokens(Ws), Text),
	msort(Ws, Sorted),
	runs(Sorted, Counts).

runs([], []).
runs([W|Ws], [W-N|Rs]) :- run(Ws, W, 1, N, Rest), runs(Rest, Rs).

run([W|Ws], W, N0, N, Rest) :- !, N1 is N0+1, run(Ws, W, N1, N, Rest).
run(Rest, _, N, N, Rest).

% Merge the most frequent adjacent pair until Max merges or none left; Splits maps each word to its tokens.
train(Counts, Max, Merges, Splits) :-
	pairs_keys_values(Counts, Words, Freqs),
	pairs_keys_values(Ws0, Words, Freqs),
	train_(Ws0, 0, Max, Merges, Ws),
	pairs_keys(Ws, Tokens),
	pairs_keys_values(Splits, Words, Tokens).

train_(Ws0, N, Max, [merge(A,B,AB,F)|Ms], Ws) :-
	N < Max,
	pair_counts(Ws0, Counts),
	Counts = [_|_],
	!,
	best(Counts, (A-B)-F),
	atom_concat(A, B, AB),
	maplist(merge_word(A, B, AB), Ws0, Ws1),
	N1 is N+1,
	train_(Ws1, N1, Max, Ms, Ws).
train_(Ws, _, _, [], Ws).

pair_counts(Ws, Counts) :-
	findall((A-B)-F, (member(Ts-F, Ws), adjacent(Ts, A, B)), Ps),
	keysort(Ps, Sorted),
	group_pairs_by_key(Sorted, Groups),
	maplist([K-Fs, K-T]>>sum_list(Fs, T), Groups, Counts).

adjacent([A,B|_], A, B).
adjacent([_|T], A, B) :- adjacent(T, A, B).

% Highest count wins; ties go to the first pair in standard order.
best([P|Ps], Best) :- foldl(better, Ps, P, Best).

better(K-F, _-F0, K-F) :- F > F0, !.
better(_, Best, Best).

merge_word(A, B, AB, Ts-F, Ts1-F) :- merge(Ts, A, B, AB, Ts1).

merge([X,Y|T], A, B, AB, [AB|R]) :- X == A, Y == B, !, merge(T, A, B, AB, R).
merge([X|T], A, B, AB, [X|R]) :- !, merge(T, A, B, AB, R).
merge([], _, _, _, []).

% Tokenize by splitting into pre-tokens and replaying the merges in the order learned.
encode(Text, Merges, Tokens) :-
	phrase(pretokens(Ws), Text),
	maplist(encode_word(Merges), Ws, Tss),
	append(Tss, Tokens).

encode_word(Merges, W, Ts) :-
	foldl([merge(A,B,AB,_), T0, T]>>merge(T0, A, B, AB, T), Merges, W, Ts).

decode(Tokens, Text) :-
	atomic_list_concat(Tokens, Text).

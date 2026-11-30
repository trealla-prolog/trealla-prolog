% A toy English grammar: it writes the training stories and judges the model's.
:- use_module(library(lists)).
:- use_module(library(pairs)).
:- use_module(library(random)).
:- use_module(library(yall)).

sentence --> np(N), vp(N).

np(N) --> word(det(N)), adjectives, word(noun(N)).

adjectives --> one_of([[], word(adj)]).

vp(N) --> one_of([
	word(iverb(N)),
	(word(iverb(N)), pp),
	(word(tverb(N)), np(_)),
	(word(tverb(N)), np(_), pp),
	(word(be(N)), word(adj))
]).

pp --> word(prep), np(_).

% Choices are tried in random order, so phrase/2 on an unbound list makes a random sentence.
one_of(Gs) --> { shuffle(Gs, Ps), member(G, Ps) }, G.

word(Cat) --> { findall(Cat-W, lex(Cat, W), CWs), shuffle(CWs, Ps), member(Cat-W, Ps) }, [W].

shuffle(Xs, Ys) :-
	maplist([X, R-X]>>random(R), Xs, Ps),
	keysort(Ps, Ss),
	pairs_values(Ss, Ys).

lex(det(sg), the).	lex(det(sg), a).	lex(det(sg), every).
lex(det(pl), the).	lex(det(pl), two).	lex(det(pl), some).	lex(det(pl), many).

lex(noun(sg), cat).	lex(noun(pl), cats).
lex(noun(sg), dog).	lex(noun(pl), dogs).
lex(noun(sg), fox).	lex(noun(pl), foxes).
lex(noun(sg), bird).	lex(noun(pl), birds).
lex(noun(sg), girl).	lex(noun(pl), girls).
lex(noun(sg), boy).	lex(noun(pl), boys).
lex(noun(sg), mouse).	lex(noun(pl), mice).
lex(noun(sg), child).	lex(noun(pl), children).

lex(adj, big).	lex(adj, small).	lex(adj, red).
lex(adj, brown).	lex(adj, happy).	lex(adj, sleepy).

lex(iverb(sg), sleeps).	lex(iverb(pl), sleep).
lex(iverb(sg), runs).	lex(iverb(pl), run).
lex(iverb(sg), sings).	lex(iverb(pl), sing).
lex(iverb(sg), jumps).	lex(iverb(pl), jump).
lex(iverb(sg), waits).	lex(iverb(pl), wait).

lex(tverb(sg), sees).	lex(tverb(pl), see).
lex(tverb(sg), chases).	lex(tverb(pl), chase).
lex(tverb(sg), likes).	lex(tverb(pl), like).
lex(tverb(sg), watches).	lex(tverb(pl), watch).
lex(tverb(sg), follows).	lex(tverb(pl), follow).

lex(be(sg), is).	lex(be(pl), are).

lex(prep, under).	lex(prep, near).	lex(prep, behind).	lex(prep, with).

% A story is one to three sentences, each with a leading space, ending in a newline.
random_story(Cs) :-
	random_between(1, 3, N),
	length(Ss, N),
	maplist([S]>>once(phrase(sentence, S)), Ss),
	foldl(story_text, Ss, Cs, ['\n']).

story_text(Ws, Cs0, Cs) :-
	atomic_list_concat(Ws, ' ', A),
	atom_chars(A, Chs),
	append([' '|Chs], ['.'|Cs], Cs0).

% Split text at full stops and parse each piece; Bad lists those that fail.
judge(Cs, Good, Bad) :-
	sentences(Cs, Ss),
	include(grammatical, Ss, Good),
	exclude(grammatical, Ss, Bad).

grammatical(Cs) :-
	words(Cs, Ws),
	phrase(sentence, Ws),
	!.

sentences(Cs, Ss) :-
	(	append(S, ['.'|Rest], Cs)
	->	Ss = [S|Ss1],
		sentences(Rest, Ss1)
	;	exclude(==(' '), Cs, []) ->
		Ss = []
	;	Ss = [Cs]
	).

words(Cs, Ws) :-
	phrase(word_atoms(Ws), Cs).

word_atoms(Ws) --> [' '], !, word_atoms(Ws).
word_atoms([W|Ws]) --> [C], !, nonspace(Cs), { atom_chars(W, [C|Cs]) }, word_atoms(Ws).
word_atoms([]) --> [].

nonspace([C|Cs]) --> [C], { C \== ' ' }, !, nonspace(Cs).
nonspace([]) --> [].

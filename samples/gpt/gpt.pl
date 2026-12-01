% Run the trained GPT: tokenize a prompt, sample a story, and judge it with the grammar.
:- ensure_loaded(model).
:- ensure_loaded(bpe).
:- ensure_loaded(grammar).
:- ensure_loaded(tokenizer).
:- ensure_loaded(weights).
:- use_module(library(ordsets)).

:- initialization((exists_file('data.pl') -> consult(data) ; true)).

% tokens(+Text): how BPE splits Text.
tokens(Text) :-
	prompt_tokens(Text, Ts),
	print(Ts),
	nl.

% story(+Prompt): continue Prompt to the end of a story and judge each sentence.
story(Prompt) :-
	story(Prompt, 0.8, 0.9).

story(Prompt, Temp, TopP) :-
	make_story(Prompt, Temp, TopP, Text),
	format("~w~n", [Text]),
	atom_chars(Text, Cs),
	judge(Cs, Good, Bad),
	length(Good, G),
	length(Bad, B),
	N is G+B,
	format("~d of ~d sentences grammatical~n", [G, N]),
	forall(member(S, Bad), show_bad(S)).

make_story(Prompt, Temp, TopP, Text) :-
	prompt_tokens(Prompt, Ts),
	maplist(token_id, Ts, Ids),
	token(NL, '\n'),
	model(M),
	generate(M, [NL|Ids], Temp, TopP, [_|Out]),
	maplist([I, T]>>token(I, T), Out, Toks),
	atomic_list_concat(Toks, Text).

% evaluate(+N): N stories from nothing; how many sentences parse, how many are new, and some that fail.
evaluate(N) :-
	evaluate(N, 0.8, 0.9).

evaluate(N, Temp, TopP) :-
	findall(G-B, (between(1, N, _), make_story([], Temp, TopP, Text), atom_chars(Text, Cs), judge(Cs, G, B)), Results),
	pairs_keys_values(Results, Gs, Bs),
	append(Gs, Good),
	append(Bs, Bad),
	length(Good, NG),
	length(Bad, NB),
	Total is NG+NB,
	Pct is 100*NG/max(1, Total),
	format("~d sentences, ~d grammatical (~1f%)~n", [Total, NG, Pct]),
	(	current_predicate(example/1)
	->	seen_sentences(Seen),
		exclude([X]>>(atom_chars(A, X), ord_memberchk(A, Seen)), Good, New),
		length(New, NN),
		format("~d of the grammatical ones never appear in the training stories~n", [NN])
	;	true
	),
	forall(limit(5, member(S, Bad)), show_bad(S)).

show_bad(S0) :-
	(	S0 = [' '|S] -> true ; S = S0 ),
	format("  not grammatical: ~s~n", [S]).

seen_sentences(Seen) :-
	findall(A, (
		example(Ids),
		maplist([I, T]>>token(I, T), Ids, Ts),
		atomic_list_concat(Ts, Text),
		atom_chars(Text, Cs),
		sentences(Cs, Ss),
		member(S, Ss),
		atom_chars(A, S)
	), As),
	sort(As, Seen).

% The model only knows tokens it saw in training.
token_id(T, I) :-
	(	token(I, T) -> true ; throw(error(domain_error(token, T), make_story/4)) ).

% Lower-case, a leading space as in training, then the merges in order.
prompt_tokens(Prompt, Ts) :-
	(	Prompt == [] -> Cs0 = [] ; atom(Prompt) -> atom_chars(Prompt, Cs0) ; Cs0 = Prompt ),
	maplist(downcase_atom, Cs0, Cs1),
	(	Cs1 == [] -> Cs = [] ; Cs = [' '|Cs1] ),
	findall(merge(A, B, AB, _), merge(A, B, AB), Merges),
	encode(Cs, Merges, Ts).

% Feed the whole sequence back in for each new token until a newline or the context is full;
% findall/3 keeps only the last row of logits and frees the rest.
generate(M, Ids0, Temp, TopP, Ids) :-
	config(context, C),
	length(Ids0, N),
	(	N >= C
	->	Ids = Ids0
	;	findall(Z, (forward(M, Ids0, Logits, _), last(Logits, Z)), [Z]),
		sample(Z, Temp, TopP, Id),
		(	token(Id, '\n')
		->	Ids = Ids0
		;	append(Ids0, [Id], Ids1),
			generate(M, Ids1, Temp, TopP, Ids)
		)
	).

% Nucleus sampling: keep the likeliest tokens up to TopP of the probability, pick among them.
sample(Logits, Temp, TopP, Id) :-
	maplist([Z, S]>>(S is Z/Temp), Logits, Ss),
	softmax(Ss, Ps),
	length(Ps, V),
	V1 is V-1,
	numlist(0, V1, Is),
	maplist([P, I, Neg-I]>>(Neg is -P), Ps, Is, Keyed),
	keysort(Keyed, Sorted),
	nucleus(Sorted, TopP, 0.0, Top),
	pairs_keys(Top, Kept),
	sum_list(Kept, Sum),
	random(R),
	X is R*Sum,
	pick(Top, X, Id).

nucleus([Neg-I|Rest], TopP, C0, [P-I|Top]) :-
	P is -Neg,
	C is C0+P,
	(	( C >= TopP ; Rest == [] ) -> Top = [] ; nucleus(Rest, TopP, C, Top) ).

pick([P-I|Rest], X, Id) :-
	(	( X < P ; Rest == [] ) -> Id = I ; X1 is X-P, pick(Rest, X1, Id) ).

model(gpt(Wte, Wpe, Bs, G, B, Wh, Bh)) :-
	param(wte, Wte),
	param(wpe, Wpe),
	config(layers, L),
	L1 is L-1,
	block_names(Ns),
	findall(Block, (
		between(0, L1, I),
		maplist([Nm, T]>>param(block(I, Nm), T), Ns, Ts),
		Block =.. [block|Ts]
	), Bs),
	param(lnf_g, G),
	param(lnf_b, B),
	param(head_w, Wh),
	param(head_b, Bh).

demo :-
	set_random(seed(42)),
	write('BPE tokens: '),
	tokens("The sleepy foxes chase two mice."),
	nl,
	forall(member(P, ["the cat", "two dogs", "a happy child", "the mice"]), (story(P), nl)),
	format("50 stories at temperature 0.8, top-p 0.9:~n", []),
	evaluate(50),
	nl,
	format("50 stories at temperature 1.5, top-p 1.0:~n", []),
	evaluate(50, 1.5, 1.0).

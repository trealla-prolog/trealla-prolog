% What the term writer does with spaces, brackets and strings, and bugs its rewrite fixed: a write_term/2 with
% variable_names in a thread crashed, a one-char tail was written "\n" with the newline in it, a string's text after a
% NUL was lost, DEL was written raw, and json(true) gave escapes JSON doesn't have.

:- initialization(main).

:- op(200, xf, &).
:- op(1100, xf, isx).
:- op(700, xfx, ===>).
:- op(200, fy, neg).

rb(T) :-
	with_output_to(string(S), writeq(T)),
	(	catch(read_term_from_chars(S, T2, []), _, fail), T2 =@= T -> true ; T2 = none ),
	format("~s", [S]), ( T2 == none -> write('   DIFFERS') ; true ), nl.

w(T, Os) :- write_term(T, Os), nl.

main :-
	% a space only where two tokens would run into one another, and either side of a word
	forall(member(T, [a+b, a= \b, a=(\+b), $$ =b, a= $$, $$ mod b, (a,-1), (a;\+b), (a| \+b), [- 1|-a], f(-,-1), 1 - -1, - -a, \+ \+a,
		{-a}, ! mod a, []-a, (a:-b,-c), ~~> /2, a:b:c, (:-a), -(2.5), +2.5, + -1, -(-), a=neg(b), -(neg(b)), (a,neg(b)), a mod neg(b), neg(neg(-(a))), neg((a,b))]), rb(T)),
	% a postfix operator, and brackets for what could take it in, or binds looser
	forall(member(T, [&(1)===>2, (&(1),2), &($$), isx(a)-b, isx((a:-b)), isx([a]), isx(\+a), -(&(a)), &(&(a)), - (1^2), +1^2, -(a^2),
		-((a,b)), (a-b)-c, a-(b-c), ((a:-b):-c), [(a:-b),(c,d)|(e:-f)], f((a:-b)), [a|isx(b)], ','(a,b,c)-1]), rb(T)),
	% strings, and the char and list tails that aren't
	Os = [quoted(true),double_quotes(true)],
	forall(member(T, ["ab", [a|b], [a|-], [a,b|(c:-d)], [1|"\n"], [1|"'"], [1|"ab"], [1|"a\x0\b"], "a\x0\b", "\x7f\", ["a",b]]), w(T, Os)),
	forall(member(T, ["abc", "abcd", [1,2,3], [1,2,3,4], [1|"abc"], f(g(h(i))), a+b+c+d, -(-(-(a))), [[[[a]]]]]), w(T, [max_depth(3)|Os])),
	forall(member(T, ['a\x0\b', '\x7f\', '[]', '{}', [], '/*', '.', 'a\\b', '\x10ffff\', 'é', 'É', '١', 'a b', '']), rb(T)),
	forall(member(T, ["\a\b\v\x1f\", "\x10000\\x1f600\", "\"\\/", "é\n"]), w(T, [json(true)|Os])),
	% names from variable_names, in a thread too
	w(f(X,X), [variable_names(['A'=X])]),
	Named = (with_output_to(string(S), write_term(f(X,Y), [variable_names(['A'=X])])), Y = done, append("f(A,", _, S), writeln(named)),
	(	current_prolog_flag(threads, false) -> Named
	;	thread_create(Named, Id), thread_join(Id, _)
	),
	% an operator term that loops, whichever side: under a - these never returned
	forall(member(G-T, [(A = -(A))-A, (B = &(B))-B, (C = C+1)-C, (D = 1+D)-D, (G1 = G1+1)-(-(G1)), (H = &(&(H)))-(-(H)), (I = &(J), J = I-1)-(-(I)), (E = [E|E])-E, (F = [a,b|F])-F]), (G, rb_loop(T))).

rb_loop(T) :- writeq(T), write('  '), write_canonical(T), nl.

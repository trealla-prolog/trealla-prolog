% Round-trip fuzz for the writer and the reader: a term writeq/1 or write_canonical/1 writes reads back as itself,
% whatever the operators, and so it does with its strings in double quotes. Each round declares operators of its own,
% their types and priorities random and many of them the same, then writes random terms of them, the standard ones,
% operator atoms, numbers, strings and lists. Seeded by round: a mismatch prints the round, how it was written, the
% text and the term, and round(R) runs that one again.

:- initialization(main).
:- use_module(library(random)).
:- use_module(library(lists)).

:- dynamic(bad/4).

rounds(120).				% seeds 1..N
terms(1500).				% a round

pick(L, X) :- length(L, N), random_integer(0, N, I), nth0(I, L, X).

names([===>, @@, ~~, #, .., neg, plus, isx, 'Q q', '!!', 'Up', 'é', x1, '[]x', &]).
types([xfx, xfy, yfx, fy, fx, xf, yf]).

% Few priorities, so operators of different types meet at the same one, the standard ones' too.

declare(Name) :-
	types(Ts), pick(Ts, T), pick([200, 200, 400, 400, 500, 700, 700, 999, 1000, 1100, 1200], P), op(P, T, Name),
	(	random_integer(0, 4, 0), pick([fy, fx], T2), \+ memberchk(T, [fy, fx, xf, yf]) ->
		pick([200, 400, 700, 1000], P2), op(P2, T2, Name)
	;	true
	).

undeclare(Name) :-
	findall(T, current_op(_, T, Name), Ts),
	forall(member(T, Ts), op(0, T, Name)).

declared(Kind, Ns) :-
	names(All),
	findall(N, (member(N, All), current_op(_, T, N), kind(T, Kind)), Ns).

kind(xfx, infix). kind(xfy, infix). kind(yfx, infix).
kind(fy, prefix). kind(fx, prefix).
kind(xf, postfix). kind(yf, postfix).

atoms([a, b, 'A', [], {}, !, -, +, *, \, \+, :-, ',', '|', ;, mod, is, dynamic, ===>, '!!', neg, plus, isx, @@, 'Q q',
	'é', '', ' ', '.', 'a b', ~~, #, .., ->, '$VAR', ^, $, '0', '_x', '/*', x1, '[]x', 'don''t']).

numbers([0, 1, -1, 2.5, -2.5, 12345678901234567890, -12345678901234567890, 1.0e10, -3]).

strings(["ab", "a", "", "\"'\\", "\n\t", "|", "é b", "ab"||x, "ab"||(-), "ab"||1]).

leaf(T) :- random_integer(0, 12, R), (R < 6 -> atoms(L) ; R < 10 -> numbers(L) ; strings(L)), pick(L, T).

% o(Infix, Prefix, Postfix) are the operators terms are made of.

gen(0, _, T) :- !, leaf(T).
gen(D, Os, T) :- D1 is D-1, random_integer(0, 20, R), gen(R, D1, Os, T).

gen(R, D, Os, T) :- R < 8, !, arg(1, Os, L), pick(L, O), gen(D, Os, A), gen(D, Os, B), T =.. [O,A,B].
gen(R, D, Os, T) :- R < 12, !, arg(2, Os, L), pick(L, O), gen(D, Os, A), T =.. [O,A].
gen(R, D, Os, T) :- R < 14, arg(3, Os, L), L \== [], !, pick(L, O), gen(D, Os, A), T =.. [O,A].
gen(14, D, Os, [A,B]) :- !, gen(D, Os, A), gen(D, Os, B).
gen(15, D, Os, {A}) :- !, gen(D, Os, A).
gen(16, D, Os, T) :- !, atoms(L), pick(L, F), gen(D, Os, A), gen(D, Os, B), gen(D, Os, C), T =.. [F,A,B,C].
gen(17, D, Os, T) :- !, atoms(L), pick(L, F), gen(D, Os, A), (F == '$VAR' -> T = A ; T =.. [F,A]).	% '$VAR'(1) is written B
gen(18, D, Os, [A|B]) :- !, gen(D, Os, A), gen(D, Os, B).
gen(_, _, _, T) :- leaf(T).

check(R, T) :-
	forall(member(F, [writeq, write_canonical, strings]), (
		with_output_to(chars(Cs), (F == strings -> write_term(T, [quoted(true),double_quotes(true)]) ; call(F, T))),
		(	append(Cs, " .", Cs1), reads_as(Cs1, T) -> true ; assertz(bad(R, F, Cs, T)) ))).

reads_as(Cs, T) :-
	catch(read_term_from_chars(Cs, T2, []), _, fail),
	T2 == T.

round(R) :-
	set_random(seed(R)),
	names(Names),
	maplist(declare, Names),
	declared(infix, I), declared(prefix, P), declared(postfix, Po),
	append(I, [+, -, *, /, :-, -->, ',', ;, ->, =, is, **, ^, mod, :, @<, =.., '|', \=, rdiv], I1),
	append(P, [-, +, \, \+, :-, ?-, dynamic], P1),
	terms(N),
	forall((between(1, N, J), D is J mod 4 + 1), (gen(D, o(I1, P1, Po), T), check(R, T))),
	maplist(undeclare, Names).

main :-
	rounds(N),
	forall(between(1, N, R), round(R)),
	findall(L-b(R, F, Cs, T), (bad(R, F, Cs, T), length(Cs, L)), Bs0),
	length(Bs0, Bad),
	format("writeq_fuzz: ~d wrong~n", [Bad]),
	keysort(Bs0, Bs),
	forall((nth1(I, Bs, _-b(R, F, Cs, T)), I =< 20), (format("round ~d, ~s: ~s   for ", [R, F, Cs]), write_canonical(T), nl)).

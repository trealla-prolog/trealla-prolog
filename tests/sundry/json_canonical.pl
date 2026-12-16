% json_canonical//1 writes RFC 8785 (JCS): the numbers of its Appendix B and section 3.2.2.3, the member order of section
% 3.2.3, by UTF-16 code units, and the escapes of section 3.2.2.2. Large integers are written as the double they become.

:- use_module(library(json)).
:- initialization(main).

numbers([
	0.0-"0", -0.0-"0", 5.0e-324-"5e-324", -5.0e-324-"-5e-324", 1.7976931348623157e308-"1.7976931348623157e+308",
	-1.7976931348623157e308-"-1.7976931348623157e+308", 9007199254740992-"9007199254740992",
	-9007199254740992-"-9007199254740992", 295147905179352830000.0-"295147905179352830000",
	9.999999999999997e22-"9.999999999999997e+22", 1.0e23-"1e+23", 1.0e21-"1e+21",
	999999999999999700000.0-"999999999999999700000", 999999999999999900000.0-"999999999999999900000",
	1.0e-6-"0.000001", 9.999999999999997e-7-"9.999999999999997e-7", 1.0e-7-"1e-7",
	333333333.33333325-"333333333.33333325", -0.0000033333333333333333-"-0.0000033333333333333333",
	1424953923781206.2-"1424953923781206.2", 4.50-"4.5", 2.0e-3-"0.002", 1.0e-27-"1e-27", 1.0e30-"1e+30",
	100.0-"100", 42-"42", -42-"-42", 9007199254740993-"9007199254740992",
	123456789012345678901234567890-"1.2345678901234568e+29", 7.120236347223045e-307-"7.120236347223045e-307"
]).

check(N, G) :-
	(	\+ \+ catch(G, E, (format("~w raised ~q~n", [N, E]), fail))
	->	format("~w ok~n", [N])
	;	format("~w failed~n", [N])
	).

canon(T, Cs) :- phrase(json_canonical(T), Cs).

key_name(Codes, string(Cs)) :- atom_codes(A, Codes), atom_chars(A, Cs).

main :-
	numbers(Ns),
	forall(member(X-Want, Ns), (format(atom(Nm), "number ~w", [X]), check(Nm, (canon(number(X), Cs), Cs == Want)))),
	check(rfc_3_2_2, (canon(pairs([string("numbers")-list([number(333333333.33333329), number(1.0e30), number(4.50), number(2.0e-3), number(0.000000000000000000000000001)]),
		string("string")-string("\x20ac\$\xf\\nA'B\"\\\\\"/"), string("literals")-list([null, boolean(true), boolean(false)])]), Cs),
		Cs == "{\"literals\":[null,true,false],\"numbers\":[333333333.3333333,1e+30,4.5,0.002,1e-27],\"string\":\"\x20ac\$\\u000f\\nA'B\\\"\\\\\\\\\\\"/\"}")),
	key_name([0x20ac], K1), key_name([0x0d], K2), key_name([0xfb33], K3), key_name([0x31, 0x30], K4), key_name([0x31], K5),
	key_name([0x1f600], K6), key_name([0x80], K7), key_name([0xf6], K8),
	check(rfc_3_2_3_order, (canon(pairs([K1-number(1), K2-number(2), K3-number(3), K4-number(4), K5-number(5), K6-number(6), K7-number(7), K8-number(8)]), Cs),
		phrase(("{", order(Os), "}"), Cs), Os == [2, 5, 4, 7, 8, 1, 6, 3])),
	check(nested, (canon(pairs([string("b")-pairs([string("d")-list([]), string("c")-pairs([])]), string("a")-list([number(1), list([string("x")])])]), Cs),
		Cs == "{\"a\":[1,[\"x\"]],\"b\":{\"c\":{},\"d\":[]}}")),
	check(controls, (atom_codes(A, [8, 9, 10, 12, 13, 0, 0x1f, 0x7f]), atom_chars(A, S), canon(string(S), Cs),
		atom_codes(W, [0'", 0'\\, 0'b, 0'\\, 0't, 0'\\, 0'n, 0'\\, 0'f, 0'\\, 0'r, 0'\\, 0'u, 0'0, 0'0, 0'0, 0'0, 0'\\, 0'u, 0'0, 0'0, 0'1, 0'f, 0x7f, 0'"]),
		atom_chars(W, Cs))),
	check(no_slash_escape, (canon(string("a/b"), Cs), Cs == "\"a/b\"")),
	check(non_ascii_as_is, (canon(string("é😀"), Cs), Cs == "\"é😀\"")),
	check(empty_name, (canon(pairs([string("")-null, string("a")-null]), Cs), Cs == "{\"\":null,\"a\":null}")),
	check(duplicate_name, catch((canon(pairs([string("a")-null, string("b")-null, string("a")-number(1)]), _), fail),
		error(domain_error(json_unique_names, string(D)), _), D == "a")),
	check(not_a_value, catch((canon(foo, _), fail), error(domain_error(json_value, foo), _), true)),
	check(bad_member, catch((canon(pairs([a-null]), _), fail), error(domain_error(json_member, a-null), _), true)),
	check(not_a_number, catch((canon(number(abc), _), fail), error(type_error(number, abc), _), true)),
	check(unbound, catch((canon(_, _), fail), error(instantiation_error, _), true)),
	check(partial_list, catch((canon(list([null|_]), _), fail), error(instantiation_error, _), true)),
	check(not_a_list, catch((canon(list([null|a]), _), fail), error(type_error(list, a), _), true)),
	check(lone_surrogate, (char_code(C, 0xd800), catch((canon(string([a, C]), _), fail), error(domain_error(json_char, C0), _), C0 == C))),
	check(too_big, (X is 10^400, catch((canon(number(X), _), fail), error(domain_error(json_number, X0), _), X0 == X))),
	check(read_back, forall(member(T, ["2.525722336173709e-78", "-1.5536301412264183e-21", "5e-324", "1.7976931348623157e+308", "0.1"]),
		(phrase(json_chars(J), T), canon(J, Cs), Cs == T))),
	check(only_generates, catch((canon(T, "null"), fail), error(instantiation_error, _), var(T))).

% The numbers the members of rfc_3_2_3_order carry, in the order they were written.
order([N|Ns]) --> member_value(N), ( "," -> order(Ns) ; { Ns = [] } ).

member_value(N) --> "\"", skip_name, "\":", [D], { atom_number(D, N) }.

skip_name --> [C], { C \== '"' }, !, skip_name.
skip_name --> [].

% library(json) parses in time linear in its input: deep nesting was exponential and long numbers cubic
:- use_module(library(json)).
:- use_module(library(lists)).
:- initialization(main).

parsed(Text, J) :- string_chars(Text, Cs), once(phrase(json_chars(J), Cs)).
written(J, Text) :- once(phrase(json_chars(J), Cs)), string_chars(Text, Cs).
answers(Cs, N, Js) :- findall(J-Cs, limit(N, catch(phrase(json_chars(J), Cs), E, J = error(E))), Js).

nest(0, "\"x\"") :- !.
nest(N, S) :- N1 is N - 1, nest(N1, S1), format(string(S), "{\"a\":~s,\"b\":[~s,1]}", [S1, S1]).
nest_depth(pairs([_-V, _]), D) :- !, nest_depth(V, D0), D is D0 + 1.
nest_depth(string(_), 0).
digits(N, D, Cs) :- length(Cs, N), maplist(=(D), Cs).
deep(J, 0) :- !, J = list([]).
deep(list([J]), N) :- N1 is N - 1, deep(J, N1).

test(nested_twice_each, (nest(12, S), parsed(S, J), nest_depth(J, 12))).
test(nested_not_last, (nest(1, S0), format(string(S), "{\"o\":~s,\"z\":[~s,~s]}", [S0, S0, S0]), parsed(S, pairs([_, _])))).
test(long_integer, (digits(20000, '7', Ds), atom_chars(A, Ds), format(string(S), "[~a,1]", [A]), parsed(S, list([number(N), number(1)])), number_chars(N, Ds))).
test(long_fraction_digits, (digits(300, '0', Zs), append(["0.", Zs, "5"], Cs), string_chars(S, Cs), parsed(S, number(F)), F > 0, F < 1.0e-299)).
test(long_exponent_digits, (digits(5000, '0', Zs), append(["1e", Zs, "3"], Cs), string_chars(S, Cs), parsed(S, number(1000)))).
test(long_string, (length(L, 200000), maplist(=(a), L), atom_chars(A, L), format(string(S), "{\"k\":\"~a\",\"z\":1}", [A]), parsed(S, pairs([_-string(T), _])), length(T, 200000))).
test(long_array, (numlist(1, 20000, Ns), atomic_list_concat(Ns, ',', A), format(string(S), "[~a]", [A]), parsed(S, list(L)), length(L, 20000), last(L, number(20000)))).
test(deep_arrays, (deep(J, 999), written(J, S), parsed(S, J2), J2 == J)).		% as deep as is read, see json_depth_limit.pl
test(numbers, (E308 is 2 * 10^308, maplist(parsed, ["0", "-0", "12", "1.5", "-2.5e3", "1E2", "1e-2", "0.05", "123E2", "2e308", "1e+2"], Js),
    Js == [number(0), number(0), number(12), number(1.5), number(-2500.0), number(100), number(0.01), number(0.05), number(12300),
           number(E308),
           number(100)])).
test(bad_numbers, \+ (member(S, ["01", "1.", ".5", "1e", "-", "+1", "1e+", "0x1"]), parsed(S, _))).
test(big_exponent_overflows, catch((parsed("1e400", _), fail), error(evaluation_error(float_overflow), _), true)).
test(bad_documents, \+ (member(S, ["[1,]", "{\"a\":1,}", "[1 2]", "{\"a\" 1}", "{a:1}", "[true,fals]", "nul", "1 2", "\"a\"x"]), parsed(S, _))).
test(whitespace, (parsed("\n[\r\n1\t, { } ,[ ]]\n", J), J == list([number(1), pairs([]), list([])]))).
test(written_first, (maplist(written, [string("a/b\n"), number(-2.5), pairs([string("k")-list([null, boolean(true)])])], Ts),
    Ts == ["\"a\\/b\\n\"", "-2.5", "{\"k\":[null,true]}"])).
test(written_alternatives, (findall(Cs, limit(3, phrase(json_chars(list([number(1)])), Cs)), L), L == ["[1]", "[1] ", "[1]  "])).
test(partial_object, (answers(['{','"',a,'"',':','1'|_], 2, L), L = [pairs([string("a")-number(1)])-Cs1, _-Cs2], Cs1 == "{\"a\":1}", Cs2 == "{\"a\":1} ")).
test(partial_array, (answers(['[','1',','|_], 1, [J-Cs]), J == list([number(1), pairs([])]), Cs == "[1,{}]")).
test(partial_string, (answers(['"',a|_], 2, [J1-Cs1, J2-Cs2]), J1 == string("a"), Cs1 == "\"a\"", J2 == string("a"), Cs2 == "\"a\" ")).

run([], 0, 0).
run([Label-Goal|Cases], Passed, Failed) :-
    ( catch(call(Goal), Error, (writeq(error(Label,Error)),nl,fail)) ->
        Result=pass, P=1, F=0
    ; Result=fail, P=0, F=1 ),
    writeq(Result-Label),nl,
    run(Cases,Ps,Fs),Passed is Ps+P,Failed is Fs+F.
main :-
    findall(Label-Goal,test(Label,Goal),Cases),run(Cases,Passed,Failed),
    format('JSON scaling: ~d passed, ~d failed~n',[Passed,Failed]),
    (Failed=:=0 -> halt ; halt(1)).

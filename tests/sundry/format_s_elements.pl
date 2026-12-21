% format/2's ~s took any list element: [0'a,foo,0'b] printed afb, -1 and f(x) were dropped or ended the text, and a
% cyclic list ran memory away. Each element is a code or a char, and the list is a list.

:- initialization(main).

t(Args) :- catch((format("~s", Args), nl), error(E, _), (writeq(E), nl)).

main :-
	t([[0'a, foo, 0'b]]),
	t([[0'a, -1, 0'b]]),
	t([[0'a, f(x), 0'b]]),
	t([[0'a, "bc", 0'd]]),
	t([[0'a, 0x110000]]),
	L = [0'a|L], t([L]),
	t([[0'a|foo]]),
	t([[0'a, _]]),
	t([[0'a|_]]),
	t([f(x)]),
	t([[0'a, 0'b]]),
	t([[a, b]]),
	t([[0'a, b]]),
	t(["xy"]),
	t([[]]).

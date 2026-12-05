% Under max_depth a list nested in a list head ignored the limit ([[[[a]]]] at 3), a compound element counted
% the list as a level ([f(g(a))] at 3 gave [f(...)]) and every element sat at the same depth. Now element i of
% a list, and the tail after it, are i levels below the first, as in its '.'/2 chain, and a list at depth D has
% max_depth-D elements, as GNU and Scryer write them. The operator cut also spaced ... off an opening bracket.
% As in SICStus, an unbound operand at the cut is written (#269) where an unbound argument is ... (#993).

:- initialization(main).

t(G) :- catch((call(G) -> true ; write(failed)), E, (write(caught(E)))), nl.

p(N, T) :- write_term(T, [max_depth(N), quoted(true)]).

wrap(I, f(I)).

main :-
	t(p(3, [[[[a]]]])),
	t(p(3, [f(g(a))])),
	t(p(3, [f(g(h(a)))])),
	t(p(4, [[a,b],[c,d],[e,f]])),
	t((Y = [Y], p(3, Y))),
	t(p(3, f([a,b,c,d,e]))),
	t(p(2, f([[a]]))),
	t(p(3, [1,2,3,4,5])),
	t(p(1, [1,2,3,4,5])),
	t(p(1, [f(a)])),
	t(p(2, [a,f(b)])),
	t(p(1, [a|f(b)])),
	t(p(3, [a|f(g(h))])),
	t(p(1, [a|1])),
	t(p(2, {[a,b]})),
	t(p(2, f(a,[b,c]))),
	t(p(3, f("abcdef"))),
	t(write_term(f("abcdef"), [max_depth(3), double_quotes(true)])),
	t(write_term(f("abcdef"), [max_depth(3), ignore_ops(true), quoted(true)])),
	t(write_term([1,2,3,4,5], [max_depth(3), ignore_ops(true), quoted(true)])),
	t(write_term(f([1,2,3,4,5]), [max_depth(3), ignore_ops(true), quoted(true)])),
	t(write_term([[a]], [max_depth(2), ignore_ops(true), quoted(true)])),
	t(p(3, f(a+b+c+d))),
	t(p(2, f(a+b))),
	t(p(2, f((a,b)))),
	t(p(2, [a+b])),
	t(p(3, -(-(-(-(a)))))),
	t(write_term(A*A, [max_depth(1), variable_names(['A'=A])])),
	t(write_term(f(B,C), [max_depth(1), variable_names(['B'=B,'C'=C])])),
	t(write_term(f(g(D,a)), [max_depth(2), variable_names(['D'=D])])),
	t(write_term(+E - +F, [max_depth(2), variable_names(['E'=E,'F'=F])])),
	t((Z = h(i), p(2, f(g(Z))))),
	t((numlist(1, 10000, Ns), maplist(wrap, Ns, Fs), with_output_to(string(S), p(20000, Fs)),
		(sub_string(S, _, _, _, "...") -> write(cut) ; string_length(S, Len), write(Len)))).

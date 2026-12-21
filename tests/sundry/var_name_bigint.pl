% print/1 and writeq/1 with numbervars wrote '$VAR'(N)'s digits for a bigint into a 256-byte buffer, starting one
% byte in, with no room checked: 10^300 aborted. A negative bigint was taken by its pointer's sign.

:- initialization(main).

main :-
	N is 10^300, with_output_to(string(S), print('$VAR'(N))), length(S, Len), writeq(Len), nl,
	M is -(10^30), print('$VAR'(M)), nl,
	print('$VAR'(27)), nl,
	K is 26 * 10^40 + 1, print('$VAR'(K)), nl.

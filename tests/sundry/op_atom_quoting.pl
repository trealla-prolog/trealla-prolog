% An infix operator atom that needs quotes was written bare by writeq ('!leq'(v,w) as v!leqw, which reads back
% differently), and one with a space was quoted by write/1 (1'a b'2). write/1 also ran an operator ending in a
% letter into its operand (v!leqw, prefix !nega), and listing left prefix and postfix operators unquoted.
% A quoted infix operator is spaced off both operands, as GNU does, so 0'!leq'1 and 'A''!leq''B' can't happen.
% Found running LPTP, whose TeX output came out as v!leqw. A fuzz of the fix found an xf operand of the
% operator's own priority written bare (a**b xf, which reads back as an operator clash).

:- initialization(main).

:- op(700, xfy, '!leq').
:- op(700, xfx, 'a b').
:- op(700, xfx, '[]x').
:- op(200, fy, '!neg').
:- op(200, xf, 'x!').
:- op(500, xfy, '').
:- op(200, xf, xf).

:- dynamic(c/1).
c(v '!leq' w).
c('!neg' a).
c(b 'x!').
c('A' '!leq' 0).

wq(T) :-
	with_output_to(atom(A), writeq(T)),
	read_term_from_atom(A, T2, []),
	write(A), write('    '), ( T2 == T -> write(same) ; write(differs(T2)) ), nl.

w(T) :-
	write(T), nl.

main :-
	forall(member(T, ['!leq'(v,w), '!leq'(1,2), '!leq'(0,1), '!leq'('A','B'), '!leq'(a,'B'), '!leq'(v,'!leq'(a,b)),
	                  'a b'(1,2), '[]x'(1,2), '!neg'(a), '!neg'(1), 'x!'(b), ''(1,2), ''(0,1), (a,b), '|'(a,b),
	                  xf(a**b), xf(a^b), xf(xf(a)), 'x!'(1**2)]),
	       wq(T)),
	forall(member(T, ['!leq'(v,w), '!leq'(1,2), 'a b'(1,2), '!neg'(a), '!neg'('A'), 'x!'(b), ''(1,2)]),
	       w(T)),
	listing(c/1).

% gcd/2 took a bit or two off its numbers at a time, so 1 rdiv 3^400000 took 3 s and grew with the square of the length;
% now it takes up to a digit off both at once, by Lehmer's algorithm, or divides when one is much the longer.

:- initialization(main).

fib(0, A, B, A, B) :- !.
fib(N, A, B, C, D) :- N1 is N-1, E is A+B, fib(N1, B, E, C, D).

% gcd(X*G, Y*G) is G for X and Y with no common factor, either way round and whatever the signs
t(Name, X, Y, G) :-
	A is X*G, B is Y*G, C is -A, D is -B,
	(	G =:= gcd(A, B), G =:= gcd(B, A), G =:= gcd(C, B), G =:= gcd(A, D), R is A rdiv B, R =:= X rdiv Y,
		Q is R*B, Q =:= A -> writeq(Name) ; writeq(wrong(Name)) ), nl.

main :-
	t(small, 9, 4, 6), t(one_digit, 2^64-1, 2^64-2, 1), t(two_digits, 2^127-1, 2^64+1, 2^63-25),
	t(powers, 3^5000, 7^3000, 11^40), t(twos, 2^3000, 3^1900, 2^700), t(unequal, 5^9000, 7^100+2, 13^20),
	t(next, 10^600+1, 10^600, 10^50+7), t(same, 1, 1, 7^900), t(multiple, 3^2000+1, 1, 5^400),
	fib(4000, 0, 1, F0, F1), t(all_quotients_1, F1, F0, 1), t(all_quotients_1, F1, F0, 2^200+5),
	forall(member(K, [63, 64, 65, 127, 128, 129, 191, 192, 193]), t(edge(K), 2^K+1, 2^K, 2^K-1)),
	forall(( member(A-B, [(2^192-1)-(2^128+1), 2^256-(2^192-2^64), (2^64*(2^64-1))-(2^64+1)]), G is gcd(A, B) ),
		( writeq(G), nl )),
	X is gcd(0, -(3^200)), ( X =:= 3^200 -> writeq(zero) ; true ), nl,
	Big is 3^2000000, Y is 1 rdiv Big, ( Y*Big =:= 1 -> writeq(big) ; true ), nl.

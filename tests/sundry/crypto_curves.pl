% library(crypto)'s named curves, in Prolog: each curve's order and generator as SWI-Prolog 11.1 gives them, its
% generator on the curve, and products checked against SWI's: by 7, by the order less one (the generator's negation)
% and by a scalar past the order. Errors are this library's own, as SWI raises OpenSSL's.

:- use_module(library(crypto)).
:- initialization(main).

curve(prime192v1, 6277101735386680763835789423176059013767194773182842284081).
curve(secp224r1, 26959946667150639794667015087019625940457807714424391721682722368061).
curve(prime256v1, 115792089210356248762697446949407573529996955224135760342422259061068512044369).
curve(secp384r1, 39402006196394479212279040100143613805079739270465446667946905279627659399113263569398956308152294913554433653942643).
curve(secp521r1, 6864797660130609714981900799081393217269435300143305409394463459185543183397655394245057746333217197532963996371363321113864768612440380340372808892707005449).
curve(secp256k1, 115792089237316195423570985008687907852837564279074904382605163141518161494337).

% secp256k1 by SWI: 7G, and 3^150+12345 times that.
k1_7(point(41948375291644419605210209193538855353224492619856392092318293986323063962044,
	48361766907851246668144012348516735800090617714386977531302791340517493990618)).
k1_big(point(21505829891763648114329055987619236494102133314575206970830385799158076338148,
	98003708678762621233683240503080860129026887322874138805529884920309963580118)).
p256_7(point(64375483017717711348634889601793836329966447963510648681625681211348943876771,
	52431391916983504423217627849020916729601969409053901192561322805962577543348)).
p384_7(point(6192706248650610585029334828875625541601599068644432283392070678800109693834576236172166289842521288047764778176737,
	22850101761352155756627808478921273213930354190738002589669451013939984415721476662192719117631561703668728764493708)).
p521_7(point(1164270129742194787021746298790404262615845385569632340556150609652209653392714737798593072499915146233094284387298092872206604386185768403662460504302349524,
	820238749192739888211492096736837212740835839662383100764162083366076000951085168184227504476659003461738201421631812073852429309662558977232294321188054299)).

tests([
	orders-forall(curve(N, O), (crypto_name_curve(N, C), crypto_curve_order(C, O))),
	negation-forall(curve(N, O), (crypto_name_curve(N, C), crypto_curve_generator(C, point(X, Y)), O1 is O - 1,
		crypto_curve_scalar_mult(C, O1, point(X, Y), point(X, Y1)), Y1 =\= Y, crypto_curve_scalar_mult(C, -1, point(X, Y), point(X, Y1)))),
	k1_generator-(crypto_name_curve(secp256k1, C), crypto_curve_generator(C, G),
		G == point(55066263022277343669578718895168534326250603453777594175500187360389116729240,
			32670510020758816978083085130507043184471273380659243275938904335757337482424)),
	k1_7-(crypto_name_curve(secp256k1, C), crypto_curve_generator(C, G), crypto_curve_scalar_mult(C, 7, G, P), k1_7(P)),
	k1_big-(crypto_name_curve(secp256k1, C), crypto_curve_order(C, O), crypto_curve_generator(C, G), S is O + 5,
		crypto_curve_scalar_mult(C, S, G, P), k1_big(P)),
	p256_7-(crypto_name_curve(prime256v1, C), crypto_curve_generator(C, G), crypto_curve_scalar_mult(C, 7, G, P), p256_7(P)),
	p384_7-(crypto_name_curve(secp384r1, C), crypto_curve_generator(C, G), crypto_curve_scalar_mult(C, 7, G, P), p384_7(P)),
	p521_7-(crypto_name_curve(secp521r1, C), crypto_curve_generator(C, G), crypto_curve_scalar_mult(C, 7, G, P), p521_7(P)),
	ecdh-forall(curve(N, _), (crypto_name_curve(N, C), crypto_curve_generator(C, G), A = 0xc0ffee, B = 0xdecade,
		crypto_curve_scalar_mult(C, A, G, PA), crypto_curve_scalar_mult(C, B, G, PB),
		crypto_curve_scalar_mult(C, B, PA, S), crypto_curve_scalar_mult(C, A, PB, S)))
]).

errs([
	unknown-crypto_name_curve(nosuch, _)-domain_error(curve, nosuch),
	unbound-crypto_name_curve(_, _)-instantiation_error,
	off_curve-(crypto_name_curve(secp256k1, C), crypto_curve_scalar_mult(C, 2, point(1, 2), _))-domain_error(point_on_curve, point(1, 2)),
	infinity-(crypto_name_curve(secp256k1, C), crypto_curve_generator(C, G), crypto_curve_order(C, O),
		crypto_curve_scalar_mult(C, O, G, _))-domain_error(finite_point, _),
	scalar-(crypto_name_curve(secp256k1, C), crypto_curve_generator(C, G), crypto_curve_scalar_mult(C, x, G, _))-type_error(integer, scalar),
	not_a_curve-crypto_curve_order(foo, _)-type_error(curve, foo)
]).

main :-
	tests(Ts),
	forall(member(N-G, Ts), check(N, G)),
	errs(Es),
	forall(member(N-G-E, Es), check(N, catch((G, fail), error(E0, _), subsumes_term(E, E0)))).

check(N, G) :-
	(	catch(G, E, (format("~w raised ~q~n", [N, E]), fail))
	->	format("~w ok~n", [N])
	;	format("~w failed~n", [N])
	).

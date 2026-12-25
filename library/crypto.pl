:- module(crypto, [
	crypto_file_hash/3,
	ed25519_new_keypair/1,
	ed25519_seed_keypair/2,
	ed25519_keypair_public_key/2,
	ed25519_sign/4,
	ed25519_verify/4,
	curve25519_generator/1,
	curve25519_scalar_mult/3,
	crypto_name_curve/2,
	crypto_curve_order/2,
	crypto_curve_generator/2,
	crypto_curve_scalar_mult/4
	]).

% As SWI-Prolog's library(crypto) has them, the predicates over a TLS library are builtins: crypto_data_hash/3,
% crypto_context_new/2 and its like, crypto_data_hkdf/4, crypto_password_hash/2,3, crypto_data_encrypt/6, crypto_data_decrypt/6 and the ECDSA ones.
% Here are those written in Prolog: crypto_file_hash/3, Ed25519 and X25519 over the TLS library's primitives, and the named curves.

:- if(predicate_property('$ed25519_sign'(_,_,_,_), built_in)).

% crypto_file_hash(+File, -Hash, +Options): the hash of a file's bytes, read a piece at a time, with the options of
% crypto_data_hash/3. encoding/1 makes no odds, where SWI's hashes the bytes as codes, by default as their UTF-8, which
% is another file's hash if any is over 127.

crypto_file_hash(File, Hash, Options) :-
	crypto_context_new(Context0, Options),
	setup_call_cleanup(
		open(File, read, Stream, [type(binary)]),
		stream_context(Stream, Context0, Context),
		close(Stream)
	),
	crypto_context_hash(Context, Hash).

stream_context(Stream, Context0, Context) :-
	(	'$crypto_stream_context'(Stream, Context0, Context1)
	->	stream_context(Stream, Context1, Context)
	;	Context = Context0
	).

% Ed25519 (RFC 8032). A key pair is the hex of a PKCS#8 v2 key with its public key, as SWI gives it, or
% private_key(ed25519(KeyPair)) as load_private_key/3 does; a public key the hex of its 32 bytes, or
% public_key(ed25519(Key)). Keys and signatures given may be hex, either case, or lists of bytes. An error over one that
% is or may be secret has SWI's form but names it, as seed, key_pair, public_key (for which a pair may be given) or
% scalar, where SWI's holds it, as an error may be logged.

ed25519_new_keypair(KeyPair) :-
	crypto_n_random_bytes(32, Seed),
	ed25519_seed_keypair(Seed, KeyPair).

ed25519_seed_keypair(Seed0, KeyPair) :-
	secret_bytes(seed, Seed0, 32, Seed),
	'$ed25519_public_key'(Seed, Public),
	append([[0x30,81,2,1,1,0x30,5,6,3,43,101,112,4,34,4,32], Seed, [0x81,33,0], Public], Bytes),
	hash_atom(Bytes, KeyPair).

ed25519_keypair_public_key(KeyPair, PublicKey) :-
	keypair_bytes(KeyPair, Bytes),
	length(Prefix, 51),
	append(Prefix, Public, Bytes),
	hash_atom(Public, PublicKey).

% Options: encoding(utf8|octet|text|hex) for Data, utf8 if not given.

ed25519_sign(KeyPair, Data0, Signature, Options) :-
	keypair_bytes(KeyPair, Bytes),
	length(Prefix, 16),
	append(Prefix, Rest, Bytes),
	length(Seed, 32),
	append(Seed, _, Rest),
	data_encoding(Options, Data0, Enc, Data),
	'$ed25519_sign'(Seed, Data, Enc, Sig),
	hash_atom(Sig, Signature).

ed25519_verify(Key, Data0, Signature0, Options) :-
	(	nonvar(Key), Key = public_key(ed25519(Key1))
	->	true
	;	Key1 = Key
	),
	secret_bytes(public_key, Key1, 32, Public),
	data_encoding(Options, Data0, Enc, Data),
	key_bytes(Signature0, 64, Signature),
	'$ed25519_verify'(Public, Data, Enc, Signature).

keypair_bytes(KeyPair, Bytes) :-
	(	nonvar(KeyPair), KeyPair = private_key(ed25519(KeyPair1))
	->	true
	;	KeyPair1 = KeyPair
	),
	secret_bytes(key_pair, KeyPair1, 83, Bytes).

data_encoding(Options, Data0, Enc, Data) :-
	(	memberchk(encoding(Enc0), Options)
	->	true
	;	Enc0 = utf8
	),
	(	var(Enc0)
	->	throw(error(instantiation_error, _))
	;	Enc0 == hex
	->	Enc = octet,
		'$crypto_hex_bytes'(Data0, Data)
	;	memberchk(Enc0, [utf8, octet, text])
	->	Enc = Enc0,
		Data = Data0
	;	throw(error(domain_error(encoding, Enc0), _))
	).

% X25519 (RFC 7748): the generator is the point 9. A scalar is an integer, taken as 32 bytes little-endian, or 32
% bytes as for a key; scalar_mult fails for a point of small order.

curve25519_generator(Generator) :-
	length(Zeros, 31),
	maplist(=(0), Zeros),
	hash_atom([9|Zeros], Generator).

curve25519_scalar_mult(Scalar0, Point0, Result) :-
	(	integer(Scalar0)
	->	(	Scalar0 < 0
		->	throw(error(type_error(nonneg, scalar), _))
		;	Scalar0 >> 256 =\= 0
		->	throw(error(domain_error(bytes(32), scalar), _))
		;	integer_bytes(32, Scalar0, Scalar)
		)
	;	secret_bytes(scalar, Scalar0, 32, Scalar)
	),
	key_bytes(Point0, 32, Point),
	'$x25519'(Scalar, Point, Bytes),
	hash_atom(Bytes, Result).

integer_bytes(0, _, []) :- !.
integer_bytes(N0, I, [B|Bs]) :-
	B is I /\ 0xff,
	I1 is I >> 8,
	N is N0 - 1,
	integer_bytes(N, I1, Bs).

% Spec as Length bytes: a list of them, or their hex.

key_bytes(Spec, Length, Bytes) :-
	(	is_list(Spec), maplist(integer, Spec)
	->	(	member(B, Spec), \+ (B >= 0, B =< 255)
		->	throw(error(type_error(byte, B), _))
		;	Bytes = Spec
		)
	;	'$crypto_hex_bytes'(Spec, Bytes)
	),
	(	length(Bytes, Length)
	->	true
	;	throw(error(domain_error(bytes(Length), Spec), _))
	).

% The same for a secret, Name in place of what an error holds of it.

secret_bytes(Name, Spec, Length, Bytes) :-
	catch(key_bytes(Spec, Length, Bytes), error(E, Ctx), true),
	(	var(E)
	->	true
	;	E =.. [F, Type, _]
	->	E1 =.. [F, Type, Name],
		throw(error(E1, Ctx))
	;	throw(error(E, Ctx))
	).

:- endif.

% Named elliptic curves over prime fields, y^2 = x^3 + ax + b mod p, all of cofactor 1, with SWI's names: points
% are point(X, Y). Scalar multiplication here is plain Prolog and not constant-time, unlike OpenSSL's in SWI. A
% point not on the curve is a domain error, as is a product that would be the point at infinity, which has no
% point(X, Y).

crypto_name_curve(Name, Curve) :-
	(	var(Name)
	->	throw(error(instantiation_error, _))
	;	curve(Name, P, A, B, G, N)
	->	Curve = '$curve'(Name, P, A, B, G, N)
	;	throw(error(domain_error(curve, Name), _))
	).

crypto_curve_order(Curve, Order) :-
	curve_term(Curve, _, _, _, _, Order).

crypto_curve_generator(Curve, Generator) :-
	curve_term(Curve, _, _, _, Generator, _).

crypto_curve_scalar_mult(Curve, Scalar, Point, Result) :-
	curve_term(Curve, P, A, B, _, N),
	(	var(Scalar)
	->	throw(error(instantiation_error, _))
	;	integer(Scalar)
	->	true
	;	throw(error(type_error(integer, scalar), _))
	),
	on_curve(Point, P, A, B),
	Point = point(X, Y),
	K is Scalar mod N,
	(	K =:= 0
	->	throw(error(domain_error(finite_point, Scalar), _))
	;	true
	),
	Bits is msb(K),
	mult(Bits, K, X, Y, P, A, inf, J),
	(	J = j(RX0, RY0, RZ), RZ =\= 0
	->	Zi is powm(RZ, P-2, P),
		Zi2 is Zi * Zi mod P,
		RX is RX0 * Zi2 mod P,
		RY is RY0 * Zi2 * Zi mod P,
		Result = point(RX, RY)
	;	throw(error(domain_error(finite_point, Scalar), _))
	).

curve_term(Curve, P, A, B, G, N) :-
	(	var(Curve)
	->	throw(error(instantiation_error, _))
	;	Curve = '$curve'(_, P, A, B, G, N)
	->	true
	;	throw(error(type_error(curve, Curve), _))
	).

on_curve(Point, P, A, B) :-
	(	var(Point)
	->	throw(error(instantiation_error, _))
	;	Point = point(X, Y), integer(X), integer(Y), X >= 0, X < P, Y >= 0, Y < P,
		(Y * Y - (X * X * X + A * X + B)) mod P =:= 0
	->	true
	;	throw(error(domain_error(point_on_curve, Point), _))
	).

% Double-and-add from the top bit in Jacobian coordinates, j(X, Y, Z) for (X/Z^2, Y/Z^3), adding the affine point.

mult(I, K, X, Y, P, A, R0, R) :-
	(	I < 0
	->	R = R0
	;	double(R0, P, A, R1),
		(	(K >> I) /\ 1 =:= 1
		->	add(R1, X, Y, P, A, R2)
		;	R2 = R1
		),
		I1 is I - 1,
		mult(I1, K, X, Y, P, A, R2, R)
	).

double(inf, _, _, inf).
double(j(X, Y, Z), P, A, R) :-
	(	Y =:= 0
	->	R = inf
	;	Y2 is Y * Y mod P,
		S is 4 * X * Y2 mod P,
		Z2 is Z * Z mod P,
		M is (3 * X * X + A * Z2 * Z2) mod P,
		X3 is (M * M - 2 * S) mod P,
		Y3 is (M * (S - X3) - 8 * Y2 * Y2) mod P,
		Z3 is 2 * Y * Z mod P,
		R = j(X3, Y3, Z3)
	).

add(inf, X, Y, _, _, j(X, Y, 1)).
add(j(X1, Y1, Z1), X2, Y2, P, A, R) :-
	Z12 is Z1 * Z1 mod P,
	U2 is X2 * Z12 mod P,
	S2 is Y2 * Z12 * Z1 mod P,
	H is (U2 - X1) mod P,
	Rr is (S2 - Y1) mod P,
	(	H =:= 0
	->	(	Rr =:= 0
		->	double(j(X1, Y1, Z1), P, A, R)
		;	R = inf
		)
	;	H2 is H * H mod P,
		H3 is H2 * H mod P,
		U1H2 is X1 * H2 mod P,
		X3 is (Rr * Rr - H3 - 2 * U1H2) mod P,
		Y3 is (Rr * (U1H2 - X3) - Y1 * H3) mod P,
		Z3 is H * Z1 mod P,
		R = j(X3, Y3, Z3)
	).

% The curves' parameters: p, a, b, the generator and its order, from SEC 2.

curve(secp256k1,
	0xfffffffffffffffffffffffffffffffffffffffffffffffffffffffefffffc2f,
	0,
	7,
	point(0x79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798,
		0x483ada7726a3c4655da4fbfc0e1108a8fd17b448a68554199c47d08ffb10d4b8),
	0xfffffffffffffffffffffffffffffffebaaedce6af48a03bbfd25e8cd0364141).
curve(prime192v1,
	0xfffffffffffffffffffffffffffffffeffffffffffffffff,
	0xfffffffffffffffffffffffffffffffefffffffffffffffc,
	0x64210519e59c80e70fa7e9ab72243049feb8deecc146b9b1,
	point(0x188da80eb03090f67cbf20eb43a18800f4ff0afd82ff1012,
		0x07192b95ffc8da78631011ed6b24cdd573f977a11e794811),
	0xffffffffffffffffffffffff99def836146bc9b1b4d22831).
curve(secp224r1,
	0xffffffffffffffffffffffffffffffff000000000000000000000001,
	0xfffffffffffffffffffffffffffffffefffffffffffffffffffffffe,
	0xb4050a850c04b3abf54132565044b0b7d7bfd8ba270b39432355ffb4,
	point(0xb70e0cbd6bb4bf7f321390b94a03c1d356c21122343280d6115c1d21,
		0xbd376388b5f723fb4c22dfe6cd4375a05a07476444d5819985007e34),
	0xffffffffffffffffffffffffffff16a2e0b8f03e13dd29455c5c2a3d).
curve(prime256v1,
	0xffffffff00000001000000000000000000000000ffffffffffffffffffffffff,
	0xffffffff00000001000000000000000000000000fffffffffffffffffffffffc,
	0x5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b,
	point(0x6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296,
		0x4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5),
	0xffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551).
curve(secp384r1,
	0xfffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffeffffffff0000000000000000ffffffff,
	0xfffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffeffffffff0000000000000000fffffffc,
	0xb3312fa7e23ee7e4988e056be3f82d19181d9c6efe8141120314088f5013875ac656398d8a2ed19d2a85c8edd3ec2aef,
	point(0xaa87ca22be8b05378eb1c71ef320ad746e1d3b628ba79b9859f741e082542a385502f25dbf55296c3a545e3872760ab7,
		0x3617de4a96262c6f5d9e98bf9292dc29f8f41dbd289a147ce9da3113b5f0b8c00a60b1ce1d7e819d7a431d7c90ea0e5f),
	0xffffffffffffffffffffffffffffffffffffffffffffffffc7634d81f4372ddf581a0db248b0a77aecec196accc52973).
curve(secp521r1,
	0x01ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff,
	0x01fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffc,
	0x0051953eb9618e1c9a1f929a21a0b68540eea2da725b99b315f3b8b489918ef109e156193951ec7e937b1652c0bd3bb1bf073573df883d2c34f1ef451fd46b503f00,
	point(0x00c6858e06b70404e9cd9e3ecb662395b4429c648139053fb521f828af606b4d3dbaa14b5e77efe75928fe1dc127a2ffa8de3348b3c1856a429bf97e7e31c2e5bd66,
		0x011839296a789a3bc0045c8a5fb42c7d1bd998f54449579b446817afbd17273e662c97ee72995ef42640c550b9013fad0761353c7086a272c24088be94769fd16650),
	0x01fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffa51868783bf2f966b7fcc0148f709a5d03bb5c9b8899c47aebb6fb71e91386409).

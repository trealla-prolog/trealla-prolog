% An integer that its C type can't hold was cut to the type's width: 256 went to a uint8 as 0, -1 as 255, and
% 2^31 to an int as -2^31, as an argument, an evaluable's argument, a struct field, an array element or a
% callback's answer. Each is now domain_error(fixed_sized_int, N), as in Scryer, a bigint out of range too.
% Skipped where no libc opens.

:- initialization(main).

libc('libc.so.6').		% glibc, where libc.so is a linker script
libc('libc.so.7').		% FreeBSD, likewise
libc('libc.so').		% macOS (opened as libc.dylib), OpenBSD
libc('msvcrt.so').		% Windows (opened as msvcrt.dll)

:- dynamic(ffi_bound/0).

:- (	libc(L), catch('$dlopen'(L, 0, H), _, fail)
	->	'$register_predicate'(H, abs, [sint], sint),
		'$register_predicate'(H, toupper, [uint8], sint),
		'$register_predicate'(H, qsort, [ptr, ulong, ulong, ptr], void),
		'$register_function'(H, toupper, [uint8], sint),
		foreign_struct(int_range_s, [uint8, sint16, uint32]),
		assertz(ffi_bound)
	;	true
	).

t(Label, Goal) :-
	(   \+ ffi_bound
	->  R = ok
	;   catch(Goal, E, true)
	->  (var(E) -> R = ok ; R = E)
	;   R = failed
	),
	format("~w: ~q~n", [Label, R]).

range(Goal, N) :-
	catch((Goal, fail), error(domain_error(fixed_sized_int, N0), _), N0 == N).

array_ok(Type, L) :-
	'$array_to_pointer'(Type, L, P),
	length(L, Len),
	'$pointer_to_array'(Type, P, Len, L1),
	'$free_struct_pointer'(P),
	L1 == L.

big(_, _, 3000000000).
zero(_, _, 0).

main :-
	t(sint_ends, (abs(-2147483647, A), A == 2147483647, abs(2147483647, _))),
	t(sint_above, range(abs(2147483648, _), 2147483648)),
	t(sint_below, range(abs(-2147483649, _), -2147483649)),
	t(sint_bigint, (B is 2^70, range(abs(B, _), B))),
	t(uint8_ends, (toupper(0, _), toupper(97, U), U == 65, toupper(255, _))),
	t(uint8_256, range(toupper(256, _), 256)),
	t(uint8_minus_one, range(toupper(-1, _), -1)),
	t(not_an_integer, catch((toupper(a, _), fail), error(type_error(integer, a), _), true)),
	t(evaluable, (X is toupper(96+1), X == 65)),
	t(evaluable_range, range(_ is toupper(2^8), 256)),
	t(array_ends, (array_ok(uint8, [0, 255]), array_ok(sint8, [-128, 127]), array_ok(uint16, [0, 65535]),
		array_ok(sint16, [-32768, 32767]), array_ok(uint32, [0, 4294967295]),
		array_ok(sint32, [-2147483648, 2147483647]), array_ok(uint64, [0, 18446744073709551615]))),
	t(array_uint8, range('$array_to_pointer'(uint8, [1, 256], _), 256)),
	t(array_uint8_negative, range('$array_to_pointer'(uint8, [-1], _), -1)),
	t(array_sint8, range('$array_to_pointer'(sint8, [128], _), 128)),
	t(array_uint16, range('$array_to_pointer'(uint16, [65536], _), 65536)),
	t(array_sint32, range('$array_to_pointer'(sint32, [-2147483649], _), -2147483649)),
	t(array_uint32, range('$array_to_pointer'(uint32, [4294967296], _), 4294967296)),
	t(array_uint64_negative, range('$array_to_pointer'(uint64, [-1], _), -1)),
	t(array_uint64_bigint, (B2 is 2^64, range('$array_to_pointer'(uint64, [B2], _), B2))),
	t(array_sint64_bigint, (B3 is 2^63, range('$array_to_pointer'(sint64, [B3], _), B3))),
	t(array_into, ('$array_to_pointer'(uint8, [0, 0], P), range('$array_into_pointer'(uint8, [1, 300], P), 300),
		'$free_struct_pointer'(P))),
	t(struct_ends, ('$struct_to_pointer'([int_range_s, 255, -32768, 4294967295], S),
		'$pointer_to_struct'(int_range_s, S, L), '$free_struct_pointer'(S), L == [int_range_s, 255, -32768, 4294967295])),
	t(struct_uint8, range('$struct_to_pointer'([int_range_s, 256, 0, 0], _), 256)),
	t(struct_sint16, range('$struct_to_pointer'([int_range_s, 0, 32768, 0], _), 32768)),
	t(struct_uint32, range('$struct_to_pointer'([int_range_s, 0, 0, -1], _), -1)),
	t(callback_answer, ('$array_to_pointer'(sint, [3, 1, 2], Q), foreign_callback(big, [ptr, ptr], sint, F),
		catch((qsort(Q, 3, 4, F), fail), error(domain_error(fixed_sized_int, 3000000000), _), true),
		foreign_callback_free(F), '$free_struct_pointer'(Q))),
	t(callback_in_range, ('$array_to_pointer'(sint, [3, 1, 2], Q2), foreign_callback(zero, [ptr, ptr], sint, F2),
		qsort(Q2, 3, 4, F2), foreign_callback_free(F2), '$free_struct_pointer'(Q2))).

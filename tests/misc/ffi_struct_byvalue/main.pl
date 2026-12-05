% Structs by value against structs.c, which ../ffi_struct_byvalue.sh builds. Fields were packed end to end, not
% at C's alignment, and a nested struct took an argument slot of its own, so it and every later argument went
% to the wrong place and its type was the inner struct's. A returned struct did not read a nested one back, and
% a string or pointer field was passed as whatever word its cell held, so an unbound one crashed the C side; it
% takes an address or text, else NULL. A struct name was read as a string whatever it was. A uint64 field past
% 2^63 was packed from a bigint's address and read back negative. A scalar field took any cell unchecked, so a
% float in an int field packed its bits, an atom its offset, an unbound one garbage and a bigint out of range 0;
% each is now the error an argument of that type gives.
% A struct argument was laid out as the struct its value named, not the signature's, so another struct's fields
% reached C unchecked and a smaller one crashed it; the value may now name only a struct of the same fields.
% A cstr or ccstr field of a returned struct came back as its address, a cstr one never freed; it is text now, a
% cstr one freed once copied as a cstr return is, and '$pointer_to_struct'/3 frees neither, the struct being C's.

:- initialization(main).

:- foreign_struct(pad, [uint8, double]).
:- foreign_struct(inner, [uint8, double]).
:- foreign_struct(outer, [sint32, inner, uint8]).
:- foreign_struct(named, [uint8, cstr]).
:- foreign_struct(no_c_type, [uint8, -sint]).
:- foreign_struct(u64pair, [uint64, uint64]).
:- foreign_struct(msg, [sint32, cstr]).
:- foreign_struct(cmsg, [sint32, ccstr]).
:- foreign_struct(msgs, [msg, msg]).

:- '$dlopen'('./tmp_ffi_struct_byvalue.so', 0, H),
	'$register_predicate'(H, pad_sum, [pad], double),
	'$register_predicate'(H, pad_then_int, [pad, sint32], sint32),
	'$register_predicate'(H, two_pads, [pad, pad], double),
	'$register_predicate'(H, make_pad, [uint8, double], pad),
	'$register_predicate'(H, outer_sum, [outer, sint32], double),
	'$register_predicate'(H, outer_out, [outer, -sint32], void),
	'$register_predicate'(H, make_outer, [sint32, uint8, double, uint8], outer),
	'$register_predicate'(H, named_len, [named], sint32),
	'$register_predicate'(H, named_len_or_null, [named], sint32),
	'$register_predicate'(H, greeting, [], ptr),
	'$register_predicate'(H, u64pair_swap, [u64pair], u64pair),
	'$register_predicate'(H, late_sum, [late], double),
	'$register_predicate'(H, give_msg, [sint32], msg),
	'$register_predicate'(H, keep_msg, [sint32], cmsg),
	'$register_predicate'(H, null_msg, [sint32], msg),
	'$register_predicate'(H, give_msgs, [], msgs),
	'$register_predicate'(H, held_msg, [], ptr),
	'$register_predicate'(H, give_two, [-cstr, -cstr], void).

t(Label, Goal) :-
	(   catch(Goal, E, true)
	->  (var(E) -> R = ok ; R = E)
	;   R = failed
	),
	format("~w: ~q~n", [Label, R]).

main :-
	t(padded_argument, (pad_sum([pad, 3, 0.5], R1), R1 =:= 3.5)),
	t(argument_after_struct, (pad_then_int([pad, 3, 0.5], 4, R2), R2 == 43)),
	t(two_structs, (two_pads([pad, 1, 0.5], [pad, 2, 0.25], R3), R3 =:= 24.0)),
	t(padded_return, (make_pad(7, 2.25, S), S = [N, 7, 2.25], atom_string(pad, N))),
	t(nested_argument, (outer_sum([outer, 1, [inner, 2, 0.5], 4], 5, R4), R4 =:= 5007.5)),
	t(output_after_nested, (outer_out([outer, 1, [inner, 2, 0.5], 4], Z), Z == 4)),
	t(nested_return, (make_outer(1, 2, 0.5, 4, O), O = [N1, 1, [N2, 2, 0.5], 4], atom_string(outer, N1), atom_string(inner, N2))),
	t(string_field_argument, (named_len([named, 1, hello], L), L == 6)),
	t(string_field_address, (greeting(A), integer(A), named_len([named, 1, A], L2), L2 == 6)),
	t(unbound_string_field_is_null, (named_len_or_null([named, 1, _], L3), L3 == -1)),
	t(uint64_fields_past_int64, (u64pair_swap([u64pair, 18446744073709551615, 9223372036854775808], U),
		U = [_, 9223372036854775808, 18446744073709551615])),
	t(unbound_struct_argument, catch(pad_sum(_, _), error(instantiation_error, _), true)),
	t(unbound_struct_name, catch(pad_sum([_, 3, 0.5], _), error(instantiation_error, _), true)),
	t(non_atom_struct_name, catch(pad_sum([1, 3, 0.5], _), error(type_error(atom, 1), _), true)),
	t(field_of_no_c_type, \+ '$struct_to_pointer'([no_c_type, 1, 2], _)),
	t(float_in_int_field, catch((pad_sum([pad, 3.0, 0.5], _), fail), error(type_error(integer, 3.0), _), true)),
	t(int_in_double_field, catch((pad_sum([pad, 3, 1], _), fail), error(type_error(float, 1), _), true)),
	t(atom_in_int_field, catch((pad_sum([pad, x, 0.5], _), fail), error(type_error(integer, x), _), true)),
	t(unbound_int_field, catch((pad_sum([pad, _, 0.5], _), fail), error(instantiation_error, _), true)),
	t(nested_field_checked, catch((outer_sum([outer, 1, [inner, 2, 5], 4], 5, _), fail), error(type_error(float, 5), _), true)),
	t(uint64_field_too_big, (B1 is 2^64, catch((u64pair_swap([u64pair, B1, 1], _), fail), error(domain_error(fixed_sized_int, B2), _), true), B2 == B1)),
	t(uint64_field_negative_bigint, (B3 is -(2^64), catch((u64pair_swap([u64pair, B3, 1], _), fail), error(domain_error(fixed_sized_int, B4), _), true), B4 == B3)),
	t(same_fields_other_name, (pad_sum([inner, 3, 0.5], R5), R5 =:= 3.5)),
	t(nested_same_fields_other_name, (outer_sum([outer, 1, [pad, 2, 0.5], 4], 5, R6), R6 =:= 5007.5)),
	t(other_fields_refused, catch((pad_sum([u64pair, 3, 4], _), fail), error(domain_error(pad, u64pair), _), true)),
	t(smaller_struct_refused, catch((outer_sum([pad, 1, 0.5], 5, _), fail), error(domain_error(outer, pad), _), true)),
	t(larger_struct_refused, catch((pad_then_int([outer, 1, [inner, 2, 0.5], 4], 7, _), fail), error(domain_error(pad, outer), _), true)),
	t(undeclared_value_struct, catch((pad_sum([nosuch, 3, 0.5], _), fail), error(existence_error(foreign_struct, nosuch), _), true)),
	t(undeclared_signature_struct, catch((late_sum([pad, 3, 0.5], _), fail), error(existence_error(foreign_struct, late), _), true)),
	t(signature_struct_declared_later, (foreign_struct(late, [uint8, double]), late_sum([late, 3, 0.5], R7), R7 =:= 3.5, late_sum([pad, 1, 0.25], R8), R8 =:= 1.25)),
	t(given_text_field, (give_msg(1, M1), M1 = [_, 1, T1], atom(T1), atom_string(T1, "given"))),
	t(kept_text_field_not_freed, (keep_msg(2, M2), keep_msg(2, M3), M2 = [_, 2, T2], M3 = [_, 2, T3], T2 == T3, atom_string(T2, "kept"))),
	t(null_text_field, (null_msg(3, M4), M4 = [_, 3, 0])),
	t(nested_text_fields, (give_msgs(M5), M5 = [_, [_, 1, T5], [_, 2, 0]], atom_string(T5, "one"))),
	t(text_field_unify_fails, \+ give_msg(1, [msg, 1, other])),
	t(pointer_to_struct_frees_nothing, (held_msg(P), '$pointer_to_struct'(msg, P, M6), '$pointer_to_struct'(msg, P, M7), M6 == M7, M6 = [_, 7, T6], atom_string(T6, "held"))),
	t(output_bound_by_earlier_output, (give_two(X, X), atom_string(X, "first"))).

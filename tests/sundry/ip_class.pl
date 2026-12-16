% ip_name/2 reading IPv6 text, and ip_class/2 as SWI-Prolog's library(socket) has it.

:- initialization(main).
:- use_module(library(socket)).

v6_loopback ?- ip_name(IP, '::1').
   IP = ip(0,0,0,0,0,0,0,1).

v6_any ?- ip_name(IP, '::').
   IP = ip(0,0,0,0,0,0,0,0).

v6_tail_zeros ?- ip_name(IP, '2001:db8::').
   IP = ip(8193,3512,0,0,0,0,0,0).

v6_full ?- ip_name(IP, '1:2:3:4:5:6:7:8').
   IP = ip(1,2,3,4,5,6,7,8).

v6_upper ?- ip_name(IP, 'FE80::a').
   IP = ip(65152,0,0,0,0,0,0,10).

v6_dotted ?- ip_name(IP, '::ffff:1.2.3.4').
   IP = ip(0,0,0,0,0,65535,258,772).

v6_one_zero ?- ip_name(IP, '1:2:3:4:5:6:7::').
   IP = ip(1,2,3,4,5,6,7,0).

v6_two_gaps ?- catch(ip_name(_, '1::2::3'), error(E, _), true).
   E = domain_error(ip_address,'1::2::3').

v6_long_group ?- catch(ip_name(_, 'abcde::'), error(E, _), true).
   E = domain_error(ip_address,'abcde::').

v6_nine ?- catch(ip_name(_, '1:2:3:4:5:6:7:8:9'), error(E, _), true).
   E = domain_error(ip_address,'1:2:3:4:5:6:7:8:9').

v6_lead_colon ?- catch(ip_name(_, ':1::'), error(E, _), true).
   E = domain_error(ip_address,':1::').

v6_dotted_left ?- catch(ip_name(_, '1.2.3.4::5'), error(E, _), true).
   E = domain_error(ip_address,'1.2.3.4::5').

v6_dotted_before_gap ?- catch(ip_name(_, 'ffff:1.2.3.4::'), error(E, _), true).
   E = domain_error(ip_address,'ffff:1.2.3.4::').

v6_dotted_lead_zero ?- catch(ip_name(_, '::ffff:010.0.0.1'), error(E, _), true).
   E = domain_error(ip_address,'::ffff:010.0.0.1').

v6_dotted_zeros ?- ip_name(IP, '::ffff:0.0.0.0').
   IP = ip(0,0,0,0,0,65535,0,0).

v6_dotted_after_gap ?- ip_name(IP, '1::1.2.3.4').
   IP = ip(1,0,0,0,0,0,258,772).

v4_still ?- ip_name(IP, '10.0.0.1').
   IP = ip(10,0,0,1).

classes ?- findall(C, (member(IP, [ip(127,0,0,1), ip(10,1,2,3), ip(100,64,0,1), ip(100,128,0,1), ip(169,254,169,254),
		ip(172,16,0,1), ip(172,32,0,1), ip(192,168,1,1), ip(8,8,8,8), ip(0,0,0,0), ip(224,0,0,1),
		ip(255,255,255,255), ip(192,0,2,1), ip(198,18,0,1), ip(203,0,113,9)]), ip_class(IP, C)), Cs).
   Cs = [loopback,private,private,global,link_local,private,global,private,global,unspecified,multicast,reserved,reserved,reserved,reserved].

classes6 ?- findall(C, (member(IP, [ip(0,0,0,0,0,0,0,1), ip(0,0,0,0,0,0,0,0), ip(0,0,0,0,0,0xffff,0x7f00,1),
		ip(0x64,0xff9b,0,0,0,0,0x0808,0x0808), ip(0xfe80,0,0,0,0,0,0,1), ip(0xfd00,0,0,0,0,0,0,1),
		ip(0xfec0,0,0,0,0,0,0,1), ip(0xff02,0,0,0,0,0,0,1), ip(0x2606,0x4700,0,0,0,0,0,1),
		ip(0x2001,0xdb8,0,0,0,0,0,1), ip(0x100,0,0,0,0,0,0,0)]), ip_class(IP, C)), Cs).
   Cs = [loopback,unspecified,loopback,global,link_local,private,private,multicast,global,reserved,reserved].

class_var ?- catch(ip_class(_, _), error(E, _), true).
   E = instantiation_error.

class_bad ?- catch(ip_class(foo, _), error(E, _), true).
   E = domain_error(ip_address,foo).

class_type ?- catch(ip_class(ip(a,0,0,1), _), error(E, _), true).
   E = type_error(integer,a).

class_part_var ?- catch(ip_class(ip(_,0,0,1), _), error(E, _), true).
   E = instantiation_error.

main :- use_module(library(quads)), run_quads.

/* - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
   Written Apr 2021 by Aram Panasenco (panasenco@ucla.edu)
   Part of Scryer Prolog.

   `json_chars//1` can be used with [`phrase_from_file/2`](src/lib/pio.pl)
   or [`phrase/2`](src/lib/dcgs.pl) to parse and generate [JSON](https://www.json.org/json-en.html).

   BSD 3-Clause License

   Copyright (c) 2021, Aram Panasenco
   All rights reserved.

   Redistribution and use in source and binary forms, with or without
   modification, are permitted provided that the following conditions are met:

   * Redistributions of source code must retain the above copyright notice, this
     list of conditions and the following disclaimer.

   * Redistributions in binary form must reproduce the above copyright notice,
     this list of conditions and the following disclaimer in the documentation
     and/or other materials provided with the distribution.

   * Neither the name of the copyright holder nor the names of its
     contributors may be used to endorse or promote products derived from
     this software without specific prior written permission.

   THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
   AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
   IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
   DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
   FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
   DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
   SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
   CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
   OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
   OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
- - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - */

:- module(json, [
                 json_chars//1
                ]).

:- use_module(library(dcgs)).
:- use_module(library(dif)).
:- use_module(library(lists)).

/*  The DCGs are written to match the McKeeman form presented on the right side of https://www.json.org/json-en.html
    as closely as possible. Note that the names in the McKeeman form conflict with the pictures on the site. */
json_chars(Internal) --> json_element(Internal).

/*  Because it's impossible to distinguish between an empty array [] and an empty string "", we distinguish between
    different types of values based on their principal functor. The principal functors match the types defined in
    the JSON Schema spec here: https://json-schema.org/draft/2020-12/json-schema-validation.html#rfc.section.6.1.1
    EXCEPT we don't yet support the integer type. There are plans for more JSON Schema support in the near future. */
json_value(pairs(Pairs))    --> json_object(Pairs).
json_value(list(List))      --> json_array(List).
json_value(string(Chars))   --> json_string(Chars).
json_value(number(Number))  --> json_number(Number).
json_value(boolean(Bool))   --> json_boolean(Bool).
json_value(null)            --> "null".

/*  We pull json_boolean out into its own predicate in order to take advantage of first argument indexing and not leave
    choice points. For more details, watch this video on decomposing arguments: https://youtu.be/FZLofckPu4A?t=1648 */
json_boolean(true) --> "true".
json_boolean(false) --> "false".

json_object([])           --> "{", json_ws, "}".
json_object([Pair|Pairs]) -->
        "{",
        json_members(Pairs, Pair),
        "}".

/*  `json_members//2` below is implemented with a lagged argument to take advantage of first argument indexing.
    This is a pure performance-driven decision that doesn't affect the logic. The predicate could equivalently be
    implementes as `json_members//1` below:
    ```
    json_members([Key-Value, Pair2 | Pairs]) --> json_member(Key, Value), ",", json_members([Pair2 | Pairs]).
    ```
    That's a logically equivalent and equally clean representation to the lagged argument. However, it leaves
    choice points, while using the lagged argument doesn't. For more info, watch: https://youtu.be/FZLofckPu4A?t=1737
    */
/*  When parsing, though, the lagged argument is unbound, so each member but the last is parsed as the last first,
    and again once "," shows it isn't: twice over for each level it is nested in. With the input bound, a look at the
    next character parses each member once, and json_members_//2 does the rest. */
json_members(Pairs, Key-Value) -->
        (   parsing ->
            json_member(Key, Value),
            json_more_members(Pairs)
        ;   json_members_(Pairs, Key-Value)
        ).

json_more_members(Pairs) -->
        (   parsing, "," -> { Pairs = [Key-Value|Pairs1] }, json_member(Key, Value), json_more_members(Pairs1)
        ;   parsing -> { Pairs = [] }
        ;   json_members_rest(Pairs)
        ).

json_members_rest([])                 --> "".
json_members_rest([Key-Value|Pairs])  --> ",", json_member(Key, Value), json_members_rest(Pairs).

json_members_([], Key-Value)               --> json_member(Key, Value).
json_members_([NextPair|Pairs], Key-Value) -->
        json_member(Key, Value),
        ",",
        json_members_(Pairs, NextPair).

json_member(string(Key), Value) --> json_ws, json_string(Key), json_ws, ":", json_element(Value).

json_array([])             --> "[", json_ws, "]".
json_array([Value|Values]) --> "[", json_elements(Values, Value), "]".

/* Also using a lagged argument with `json_elements_//2` to take advantage of first-argument indexing, and parsing
   as `json_members//2` does */
json_elements(Values, Value) -->
        (   parsing ->
            json_element(Value),
            json_more_elements(Values)
        ;   json_elements_(Values, Value)
        ).

json_more_elements(Values) -->
        (   parsing, "," -> { Values = [Value|Values1] }, json_element(Value), json_more_elements(Values1)
        ;   parsing -> { Values = [] }
        ;   json_elements_rest(Values)
        ).

json_elements_rest([])             --> "".
json_elements_rest([Value|Values]) --> ",", json_element(Value), json_elements_rest(Values).

json_elements_([], Value)                 --> json_element(Value).
json_elements_([NextValue|Values], Value) -->
        json_element(Value),
        ",",
        json_elements_(Values, NextValue).

json_element(Value) --> json_ws, json_value(Value), json_ws.

json_string(Chars) --> "\"", json_characters(Chars), "\"".

/*  Inside a string the parse is unique, and in generation the answers after the first can't be reached through
    json_chars//1, the lazy whitespace after every string coming first. So when the input is bound, or the text a
    list, a path with no choice point per character gives that answer, and json_characters_//1 does the rest. */
json_characters(Chars, S0, S) :-
        (   nonvar(S0) -> json_chars_in(S0, Chars, S)
        ;   is_list(Chars) -> json_chars_out(Chars, S0, S)
        ;   json_characters_(Chars, S0, S)
        ).

json_characters_("")           --> "".
json_characters_([Char|Chars]) --> json_character(Char), json_characters_(Chars).

json_chars_in(S0, Chars, S) :-
        (   nonvar(S0), S0 = [Char|S1], nonvar(Char) ->
            (   Char == '"' -> Chars = [], S = S0
            ;   Char == ('\\') ->
                Chars = [C|Cs],
                (   json_bound(11, S1) -> once(json_character(C, S0, S2)) ; json_character(C, S0, S2) ),
                json_chars_in(S2, Cs, S)
            ;   char_code(Char, Code), Code >= 32, \+ json_surrogate(Code),
                Chars = [Char|Cs],
                json_chars_in(S1, Cs, S)
            )
        ;   json_characters_(Chars, S0, S)
        ).

% The next N characters, or all to the end, are known: the longest escape is a surrogate pair's.
json_bound(N, L) :-
        (   N =:= 0 -> true
        ;   L == [] -> true
        ;   nonvar(L), L = [C|T], nonvar(C), N1 is N - 1, json_bound(N1, T)
        ).

json_chars_out([], S, S).
json_chars_out([Char|Chars], S0, S) :-
        (   var(Char) -> json_character(Char, S0, S1)
        ;   escape_char(Char, PrintChar) -> S0 = ['\\', PrintChar|S1]
        ;   char_code(Char, Code), Code >= 32, \+ json_surrogate(Code) -> S0 = [Char|S1]
        ;   once(json_character(Char, S0, S1))
        ),
        json_chars_out(Chars, S1, S).

/*  Note on variable instantiation checks (`var/1` and `nonvar/1`) used below and in Prolog in general.
    Instantiation checks should never be used to change the logic of your program. Instead, they are one of
    many tools to adjust the 'control' or 'search strategy' used by Prolog to execute the logic of your program.
    For a general overview of the idea, read Bob Kowalski's "Algorithm = Logic + Control":
    https://www.doc.ic.ac.uk/~rak/papers/algorithm%20=%20logic%20+%20control.pdf
    For an introduction to search strategies in Prolog, read: https://www.metalevel.at/prolog/sorting#searching
    It's tempting to use instantiation checks to be more strict while generating and more relaxed while parsing.
    In fact, the early version of this library aimed to return exactly one result when generating. However, doing that
    is **wrong** and leads to difficult-to-catch bugs. Instead, adjust the search strategy to return the most ideal
    and strictest answer FIRST and then return less ideal answers on backtracking.
    As an example, consider a string containing just the forward slash. The JSON standard recommends the forward slash
    be escaped with a backslash, but allows it to not be escaped. Attempting to force stricter behavior with
    instantiation checks can lead to this confusing mess:
    ```
    phrase(json:json_characters("/"), External).
       External = "\\/".
    ?- phrase(json:json_characters(Internal), "/").
       Internal = "/"
    ;  false.
    ?- phrase(json:json_characters("/"), "/").
    false.
    ```
    To avoid such bugs, never use instantiation checks to reduce the number of right answers, but rather to adjust
    the *path* used to traverse those answers. */

escape_char('"', '"').
escape_char('\\', '\\').
escape_char('/', '/').
escape_char('\b', 'b').
escape_char('\f', 'f').
escape_char('\n', 'n').
escape_char('\r', 'r').
escape_char('\t', 't').

json_character(EscapeChar) -->
        { escape_char(EscapeChar, PrintChar) },
        "\\",
        [PrintChar].
json_character(PrintChar)  -->
    [PrintChar],
    { dif(PrintChar, '\\'),
      dif(PrintChar, '"'),
      char_code(PrintChar, PrintCharCode),
      PrintCharCode >= 32,
      \+ json_surrogate(PrintCharCode) }.
json_character(EscapeChar) -->
        { (   nonvar(EscapeChar) -> char_code(EscapeChar, Code) ; true ) },
        json_escape(Code),
        { char_code(EscapeChar, Code) }.

% Characters beyond the BMP are escaped as a UTF-16 surrogate pair (RFC 8259, section 7).
json_escape(Code) -->
        { (   nonvar(Code) -> Code =< 0xffff ; true ) },
        "\\u",
        json_hex4(Code),
        { \+ json_surrogate(Code) }.
json_escape(Code) -->
        { (   nonvar(Code) ->
              Code > 0xffff,
              High is 0xd800 + (Code - 0x10000) // 0x400,
              Low is 0xdc00 + (Code - 0x10000) mod 0x400
          ;   true
          ) },
        "\\u",
        json_hex4(High),
        { High >= 0xd800, High =< 0xdbff },
        "\\u",
        json_hex4(Low),
        { Low >= 0xdc00, Low =< 0xdfff,
          Code is 0x10000 + (High - 0xd800) * 0x400 + (Low - 0xdc00) }.

json_surrogate(Code) :- Code >= 0xd800, Code =< 0xdfff.

json_hex4(Code) -->
        { (   nonvar(Code) ->
              H1 is (Code // 16^3) mod 16,
              H2 is (Code // 16^2) mod 16,
              H3 is (Code // 16^1) mod 16,
              H4 is (Code // 16^0) mod 16
          ;   true
          ) },
        json_hex(H1),
        json_hex(H2),
        json_hex(H3),
        json_hex(H4),
        { Code is H1 * 16^3 + H2 * 16^2 + H3 * 16 + H4 }.

json_hex(Digit) --> json_digit(Digit).
json_hex(10)    --> "a".
json_hex(11)    --> "b".
json_hex(12)    --> "c".
json_hex(13)    --> "d".
json_hex(14)    --> "e".
json_hex(15)    --> "f".
json_hex(10)    --> "A".
json_hex(11)    --> "B".
json_hex(12)    --> "C".
json_hex(13)    --> "D".
json_hex(14)    --> "E".
json_hex(15)    --> "F".

/*  I can't think of any alternatives to using `number_chars/2` when generating, though this leads
    to under-reporting of correct solutions. At least matching solutions unify when both are instantiated...
    ```
    ?- phrase(json:json_number(N), "123E2").
       N = 12300
    ;  false.
    ?- phrase(json:json_number(12300), Cs).
       Cs = "12300".
    ?- phrase(json:json_number(12300), "123E2").
       true
    ;  false.
    ```
*/
parsing, [C] --> [C], { nonvar(C) }.

/*  A number whose characters are all bound is read in one pass, its digits by number_chars/2: backtracking a digit
    at a time, json_digits//2 took time cubic in their length. */
json_number(Number) -->
        (   json_number_bound ->
            json_number_in(Number)
        ;   parsing ->
            json_sign_noplus(Sign),
            json_integer(Integer),
            json_fraction(Fraction),
            json_exponent(Exponent),
            { json_number_value(Sign, Integer, Fraction, Exponent, Number) }
        ;   { number_chars(Number, NumberChars) },
            NumberChars
        ).

% An exponent past a double's is a float's, so 1e400 overflows as 1.5e400 does, rather than building 10^400.
json_number_value(Sign, Integer, Fraction, Exponent, Number) :-
        (   Exponent >= 0, Exponent =< 308 ->
            Base = 10
        ;   Base = 10.0
        ),
        Number is Sign * (Integer + Fraction) * Base ^ Exponent.

json_number_bound(S, S) :- nonvar(S), S = [C|_], nonvar(C), json_number_bound_(S).

json_number_bound_(S) :-
        nonvar(S),
        (   S == [] -> true
        ;   S = [C|T], nonvar(C),
            (   memberchk(C, ['0','1','2','3','4','5','6','7','8','9','-','+','.',e,'E']) -> json_number_bound_(T)
            ;   true
            )
        ).

json_number_in(Number) -->
        (   "-" -> { Sign = -1 } ; { Sign = 1 } ),
        (   "0" -> { Integer = 0 }
        ;   [D], { D @>= '1', D @=< '9' }, json_digit_chars(Ds), { number_chars(Integer, [D|Ds]) }
        ),
        (   "." -> json_digit_chars([F|Fs]), { number_chars(Value, [F|Fs]), length([F|Fs], N), Fraction is Value / 10.0 ^ N }
        ;   { Fraction = 0 }
        ),
        (   ( "e" ; "E" ) ->
            (   "-" -> { ESign = -1 } ; "+" -> { ESign = 1 } ; { ESign = 1 } ),
            json_digit_chars([E|Es]),
            { number_chars(EValue, [E|Es]), Exponent is ESign * EValue }
        ;   { Exponent = 0 }
        ),
        { json_number_value(Sign, Integer, Fraction, Exponent, Number) }.

json_digit_chars(Ds) -->
        (   [D], { D @>= '0', D @=< '9' } -> { Ds = [D|Ds1] }, json_digit_chars(Ds1)
        ;   { Ds = [] }
        ).

json_integer(Digit)      --> json_digit(Digit).
json_integer(TotalValue) -->
        json_onenine(FirstDigit),
        json_digits(RemainingValue, Power),
        { TotalValue is FirstDigit * 10 ^ (Power + 1) + RemainingValue }.

json_digits(Digit, 0)     --> json_digit(Digit).
json_digits(Value, Power) -->
        json_digit(FirstDigit),
        json_digits(RemainingValue, NextPower),
        { Power is NextPower + 1,
          Value is FirstDigit * 10^Power + RemainingValue }.

json_digit(0)     --> "0".
json_digit(Digit) --> json_onenine(Digit).

json_onenine(1) --> "1".
json_onenine(2) --> "2".
json_onenine(3) --> "3".
json_onenine(4) --> "4".
json_onenine(5) --> "5".
json_onenine(6) --> "6".
json_onenine(7) --> "7".
json_onenine(8) --> "8".
json_onenine(9) --> "9".

json_fraction(0)        --> "".
json_fraction(Fraction) -->
        ".",
        json_digits(Value, Power),
        { Fraction is Value / 10.0 ^ (Power + 1) }.

json_exponent(0)        --> "".
json_exponent(Exponent) -->
        json_exponent_signifier,
        json_sign(Sign),
        json_digits(Value, _),
        { Exponent is Sign * Value }.

json_exponent_signifier --> "E".
json_exponent_signifier --> "e".

json_sign_noplus(1)  --> "".
json_sign_noplus(-1) --> "-".

json_sign(Sign) --> json_sign_noplus(Sign).
json_sign(1)    --> "+".

/* Make `json_ws/0` greedy when parsing, lazy when generating */
json_ws_empty --> "".
json_ws_nonempty --> " ".
json_ws_nonempty --> "\n".
json_ws_nonempty --> "\r".
json_ws_nonempty --> "\t".
json_ws_greedy --> json_ws_nonempty, json_ws_greedy.
json_ws_greedy --> json_ws_empty.
json_ws_lazy --> json_ws_empty.
json_ws_lazy --> json_ws_nonempty, json_ws_lazy.
json_ws -->
        (   parsing ->
            json_ws_in
        ;   json_ws_lazy
        ).

% No token starts with whitespace, so while the input is bound the greedy answer is the only one.
json_ws_in -->
        (   parsing, json_ws_nonempty -> json_ws_in
        ;   parsing -> ""
        ;   json_ws_greedy
        ).

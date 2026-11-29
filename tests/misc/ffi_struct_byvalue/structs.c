// Structs by value for ../ffi_struct_byvalue.sh, each with gaps the C compiler pads.

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

struct pad { uint8_t a; double b; };
struct inner { uint8_t x; double y; };
struct outer { int32_t n; struct inner in; uint8_t z; };

double pad_sum(struct pad p) { return p.a + p.b; }
double late_sum(struct pad p) { return p.a + p.b; }
int32_t pad_then_int(struct pad p, int32_t k) { return k * 10 + p.a; }
double two_pads(struct pad p, struct pad q) { return p.a + p.b + 10 * (q.a + q.b); }
struct pad make_pad(uint8_t a, double b) { struct pad p = {a, b}; return p; }
double outer_sum(struct outer o, int32_t k) { return o.n + o.in.x + o.in.y + o.z + k * 1000.0; }
void outer_out(struct outer o, int32_t *out) { *out = o.z; }
struct outer make_outer(int32_t n, uint8_t x, double y, uint8_t z) { struct outer o = {n, {x, y}, z}; return o; }

struct named { uint8_t tag; const char *name; };
int32_t named_len(struct named s) { return (int32_t)strlen(s.name) + s.tag; }
int32_t named_len_or_null(struct named s) { return s.name ? (int32_t)strlen(s.name) : -1; }
const char *greeting(void) { return "hello"; }

struct u64pair { uint64_t a, b; };
struct u64pair u64pair_swap(struct u64pair p) { struct u64pair r = {p.b, p.a}; return r; }

// Text C gives away (cstr), keeps (ccstr) or leaves NULL, in a returned struct, in a struct C still holds, and in outputs.

struct msg { int32_t code; char *text; };
struct msg give_msg(int32_t c) { struct msg m = {c, strdup("given")}; return m; }
struct msg keep_msg(int32_t c) { static char s[] = "kept"; struct msg m = {c, s}; return m; }
struct msg null_msg(int32_t c) { struct msg m = {c, NULL}; return m; }
struct msgs { struct msg a, b; };
struct msgs give_msgs(void) { struct msgs p = {{1, strdup("one")}, {2, NULL}}; return p; }
struct msg *held_msg(void) { static char s[] = "held"; static struct msg m = {7, s}; return &m; }
void give_two(char **a, char **b) { *a = strdup("first"); *b = strdup("second"); }

#pragma once

#include <inttypes.h>

// This is an intrusive list & as such the *lnode*
// header must be used as the first field of any struct.

#if (__STDC_VERSION__ >= 201112L) && USE_THREADS
#include <stdatomic.h>
#define list_atomic _Atomic
#else
#define list_atomic volatile
#endif

// Aligned as GCC 11 on 32-bit x86 aligns an _Atomic one anyway, which keeps it from noting that change (-Wpsabi)
typedef list_atomic int64_t list_refcnt __attribute__((aligned(8)));

typedef struct lnode_ {
	struct lnode_ *prev, *next;
} lnode;

typedef struct {
	lnode *front, *back;
	list_refcnt cnt;
} list;

void list_push_front(list *l, void *new);
void list_push_back(list *l, void *new);
void list_insert_after(list *l, void *old, void *new);
void *list_remove(list *l, void *old);
void *list_pop_front(list *l);
void *list_pop_back(list *l);
void list_append(list *l, list *from);

void *list_front(list *l);
void *list_back(list *l);
void *list_prev(void *n);
void *list_next(void *n);

inline static void list_init(list *l) { l->front = l->back = 0; l->cnt = 0; }

inline static int64_t list_count(list *l) { return l->cnt; }


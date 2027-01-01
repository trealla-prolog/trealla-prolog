#pragma once

#include <stdbool.h>
#include <stddef.h>

// C11's _Thread_local, else GNU C's __thread (gcc before 4.9, or C99 mode)

#if !USE_THREADS
#define pl_thread_local
#elif (__STDC_VERSION__ >= 201112L) && !(defined(__GNUC__) && !defined(__clang__) && ((__GNUC__ * 100 + __GNUC_MINOR__) < 409))
#define pl_thread_local _Thread_local
#else
#define pl_thread_local __thread
#endif

void *tpl_malloc(size_t size);
void *tpl_calloc(size_t count, size_t size);
void *tpl_realloc(void *ptr, size_t size);
void tpl_free(void *ptr);
char *tpl_strdup(const char *src);

// How many of this thread's allocations have failed, so a load can tell that one did however deep it was, or dealt with
// by what it was for. Set back after a goal it ran, which was told.

unsigned alloc_failures(void);
void alloc_failures_forget(unsigned n);

// Accounts: what a thread allocates while it has one entered is charged to it, and freed, on any thread, credited back.
// Account 0 is none; where the header has no room for one (32-bit), none is ever opened.

unsigned alloc_account_open(size_t limit);
bool alloc_accounts_kept(void);
void alloc_account_close(unsigned a);
unsigned alloc_account_entered(void);
void alloc_account_enter(unsigned a);
bool alloc_account_over(unsigned a);

#define TPL_malloc tpl_malloc
#define TPL_calloc tpl_calloc
#define TPL_realloc tpl_realloc
#define TPL_free tpl_free
#define TPL_strdup tpl_strdup

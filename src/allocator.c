#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "allocator.h"
#include "tpl_features.h"
#include "trealla.h"

// Which stripe an allocation was counted against is packed into the
// top bits of size rather than given a field of its own: long double is
// 8 bytes on arm64 and every other member is 8 too, so a separate
// unsigned would take this union from 8 bytes to 16 - an extra 8 bytes
// on every allocation in the process, which is a poor trade for
// bookkeeping nobody reads.
//
// It has to be per allocation and not per thread: a block allocated on
// one thread is routinely freed on another, and crediting the free to
// the freeing thread's stripe would let stripes drift arbitrarily far
// apart, taking their peaks with them.

typedef union allocation_header_ {
	struct {
		size_t size;
	} info;
	long double align_long_double;
	void *align_pointer;
	uint64_t align_u64;
	char align_pad[(sizeof(long double) + 7) & ~(size_t)7];	// i386's 12-byte long double left every refcount 4-aligned
} allocation_header;

static void *default_malloc(void *context, size_t size)
{
	(void)context;
	return malloc(size);
}

static void *default_realloc(void *context, void *ptr, size_t size)
{
	(void)context;
	return realloc(ptr, size);
}

static void default_free(void *context, void *ptr)
{
	(void)context;
	free(ptr);
}

static pl_allocator s_allocator = {
	.struct_size = sizeof(pl_allocator),
	.context = NULL,
	.malloc_fn = default_malloc,
	.realloc_fn = default_realloc,
	.free_fn = default_free,
};

static int s_locked;

// The accounting below is reporting only - nothing in the engine reads
// it to decide anything - but it used to be four process-wide counters
// hit by every single malloc and free: an add to the byte count, an add
// to the allocation count, a CAS loop on the peak, and an
// unconditional store to s_locked. Atomic read-modify-writes on shared
// cache lines do not show up as lock contention, in sys time or as
// spinning; they simply make every allocation wait its turn for the
// line. On samples/skynet.pl - millions of allocations across
// several threads - that alone was worth 1.5x at four threads and 2.1x
// at ten, and was what stopped ten threads from beating one.
//
// So the counters are striped: a thread picks a stripe once and keeps
// it, and pl_get_allocator_stats() sums them. current_bytes,
// allocation_count and failure_count stay exact - a sum of stripes is
// the same number, and unsigned wraparound in a single stripe cancels
// in the sum even for the traffic that crosses stripes.
//
// peak_bytes is the one that cannot: a true process-wide peak needs the
// process-wide total on every allocation, which is exactly the read
// being removed. What is reported instead is the sum of per-stripe
// peaks - an upper bound, and an exact answer whenever only one stripe
// is in use. That covers every consumer this has: pl_get_allocator_stats()
// is called from samples/embed.c, samples/allocator.c,
// samples/freestanding.c and ports/arduino-nano-esp32, all single
// threaded. A program with enough threads to blur the peak is one with
// nothing reading it.

// Six bits of the size word name the stripe, which is why there are 64
// of them, and sixteen above them the account (see alloc_account_open()).
// Only where size_t is 64 bits: that leaves 2^42-1 (4TB) as the largest
// single allocation, which is not a limit anything can reach, where 32 bits
// would leave 64MB, which is. A 32-bit target keeps the single unstriped
// counter it always had, and no accounts - those are the freestanding and
// embedded builds, single threaded, with nothing to contend. A build without
// nodes has no sandboxes, so no accounts either.

#if USE_THREADS && (SIZE_MAX > 0xFFFFFFFFu)
#define ALLOC_STRIPE_BITS 6
#else
#define ALLOC_STRIPE_BITS 0
#endif

#if TPL_FEATURE_NODES && (SIZE_MAX > 0xFFFFFFFFu)
#define ALLOC_ACCOUNT_BITS 16
#else
#define ALLOC_ACCOUNT_BITS 0
#endif

#define ALLOC_STRIPES (1u << ALLOC_STRIPE_BITS)
#define ALLOC_ACCOUNTS (1u << ALLOC_ACCOUNT_BITS)
#define ALLOC_TAG_BITS (ALLOC_STRIPE_BITS + ALLOC_ACCOUNT_BITS)
#define ALLOC_SIZE_BITS ((sizeof(size_t) * 8) - ALLOC_TAG_BITS)

#if ALLOC_TAG_BITS
#define ALLOC_MAX_SIZE ((((size_t)1) << ALLOC_SIZE_BITS) - 1)
#else
#define ALLOC_MAX_SIZE SIZE_MAX
#endif

#if ALLOC_STRIPE_BITS
#define ALLOC_STRIPE_PAD 128				// two cache lines on Apple silicon
#else
#define ALLOC_STRIPE_PAD (4 * sizeof(size_t))
#endif

typedef struct {
	size_t current_bytes;
	size_t peak_bytes;
	size_t allocation_count;
	size_t failure_count;
	char pad[ALLOC_STRIPE_PAD - (4 * sizeof(size_t))];
} alloc_stripe;

static alloc_stripe s_stripes[ALLOC_STRIPES];

static size_t counter_load(const size_t *counter)
{
	return __atomic_load_n(counter, __ATOMIC_RELAXED);
}

static void counter_add(size_t *counter, size_t amount)
{
	__atomic_add_fetch(counter, amount, __ATOMIC_RELAXED);
}

static void counter_sub(size_t *counter, size_t amount)
{
	__atomic_sub_fetch(counter, amount, __ATOMIC_RELAXED);
}

// A thread's stripe and the account it has entered, together so one look at thread-local storage finds both.

typedef struct {
	unsigned stripe;			// 0 = not yet picked
	unsigned account;
	unsigned failures;
} alloc_thread;

static pl_thread_local alloc_thread t_alloc;

// Handed out round-robin and remembered for the life of the thread, so
// a thread's own allocations stay on one line. More threads than
// stripes share, which costs contention and nothing else.

#if USE_THREADS
static unsigned s_next_stripe;

static unsigned my_stripe(alloc_thread *t)
{
	if (!t->stripe)
		t->stripe = (__atomic_fetch_add(&s_next_stripe, 1, __ATOMIC_RELAXED) % ALLOC_STRIPES) + 1;

	return t->stripe - 1;
}
#else
static unsigned my_stripe(alloc_thread *t) { (void)t; return 0; }
#endif

// An account: what is charged to it and not yet freed, against a limit. A sandbox's task opens one for its memory, so
// what it holds is known whatever holds it, strings and bigints included, and closes it when it ends. What it left
// still counted, a string another actor keeps, say, stays with the account: whoever opens it next is measured from
// there, so that, freed, it gives them no more than it was. The table is made on the first open.

typedef struct {
	size_t bytes;
	size_t base;				// bytes when it was opened
	size_t limit;
	bool in_use, tripped;		// tripped: an allocation was refused, see account_admits()
	char pad[64 - (3 * sizeof(size_t)) - (2 * sizeof(bool))];
} alloc_account;

static alloc_account *s_accounts;
static unsigned s_next_account;

static size_t account_used(const alloc_account *ac)
{
	size_t bytes = __atomic_load_n(&ac->bytes, __ATOMIC_RELAXED);
	return bytes > ac->base ? bytes - ac->base : 0;
}

// A large allocation that would take an account past twice its limit is refused, which the engine reports as a
// resource error. Small ones go on, so a refusal's error can be made and handled; the holder ends at its next goal.

#define ALLOC_REFUSE_MIN 4096

static bool account_admits(unsigned a, size_t size)
{
	alloc_account *ac = &s_accounts[a];

	if (size < ALLOC_REFUSE_MIN)
		return true;

	size_t used = account_used(ac);

	if ((used <= (2 * ac->limit)) && (size <= ((2 * ac->limit) - used)))
		return true;

	__atomic_store_n(&ac->tripped, true, __ATOMIC_RELAXED);
	return false;
}

unsigned alloc_account_open(size_t limit)
{
#if ALLOC_ACCOUNT_BITS
	if (!limit)
		return 0;

	alloc_account *table = __atomic_load_n(&s_accounts, __ATOMIC_ACQUIRE);

	if (!table) {
		alloc_account *t = calloc(ALLOC_ACCOUNTS, sizeof(alloc_account));
		if (!t) return 0;
		alloc_account *expected = NULL;

		if (__atomic_compare_exchange_n(&s_accounts, &expected, t, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE))
			table = t;
		else {
			free(t);
			table = expected;
		}
	}

	for (unsigned i = 0; i < ALLOC_ACCOUNTS; i++) {
		unsigned a = (__atomic_fetch_add(&s_next_account, 1, __ATOMIC_RELAXED) % (ALLOC_ACCOUNTS - 1)) + 1;
		alloc_account *ac = &table[a];
		bool expected = false;

		if (!__atomic_compare_exchange_n(&ac->in_use, &expected, true, false, __ATOMIC_ACQ_REL, __ATOMIC_RELAXED))
			continue;

		ac->base = __atomic_load_n(&ac->bytes, __ATOMIC_RELAXED);
		ac->limit = limit;
		__atomic_store_n(&ac->tripped, false, __ATOMIC_RELEASE);
		return a;
	}
#else
	(void)limit;
#endif
	return 0;
}

bool alloc_accounts_kept(void)
{
	return ALLOC_ACCOUNT_BITS != 0;
}

void alloc_account_close(unsigned a)
{
	if (a)
		__atomic_store_n(&s_accounts[a].in_use, false, __ATOMIC_RELEASE);
}

unsigned alloc_account_entered(void)
{
	return t_alloc.account;
}

void alloc_account_enter(unsigned a)
{
	t_alloc.account = a;
}

// Past its limit, or an allocation refused.

bool alloc_account_over(unsigned a)
{
	const alloc_account *ac = &s_accounts[a];
	return __atomic_load_n(&ac->tripped, __ATOMIC_RELAXED) || (account_used(ac) > ac->limit);
}

static void update_peak(alloc_stripe *st, size_t current)
{
	size_t peak = counter_load(&st->peak_bytes);

	while ((current > peak) && !__atomic_compare_exchange_n(&st->peak_bytes,
		&peak, current, false, __ATOMIC_RELAXED, __ATOMIC_RELAXED))
		;
}

static void count_failure(void)
{
	t_alloc.failures++;
	counter_add(&s_stripes[my_stripe(&t_alloc)].failure_count, 1);
}

unsigned alloc_failures(void) { return t_alloc.failures; }
void alloc_failures_forget(unsigned n) { t_alloc.failures = n; }

static void header_set(allocation_header *header, size_t size, unsigned idx, unsigned account)
{
	(void)idx;
	(void)account;
#if ALLOC_STRIPE_BITS
	size |= ((size_t)idx) << ALLOC_SIZE_BITS;
#endif
#if ALLOC_ACCOUNT_BITS
	size |= ((size_t)account) << (ALLOC_SIZE_BITS + ALLOC_STRIPE_BITS);
#endif
	header->info.size = size;
}

static size_t header_size(const allocation_header *header)
{
#if ALLOC_TAG_BITS
	return header->info.size & ALLOC_MAX_SIZE;
#else
	return header->info.size;
#endif
}

static unsigned header_stripe(const allocation_header *header)
{
#if ALLOC_STRIPE_BITS
	return (unsigned)((header->info.size >> ALLOC_SIZE_BITS) & (ALLOC_STRIPES - 1));
#else
	(void)header;
	return 0;
#endif
}

static unsigned header_account(const allocation_header *header)
{
#if ALLOC_ACCOUNT_BITS
	return (unsigned)(header->info.size >> (ALLOC_SIZE_BITS + ALLOC_STRIPE_BITS));
#else
	(void)header;
	return 0;
#endif
}

// ALLOC_MAX_SIZE, not SIZE_MAX, so a size can never run into the bits
// the stripe is packed into. Nothing can request that much on a 64-bit
// host, and a request that somehow did would get the NULL and the
// counted failure it deserves rather than a corrupted header.

static bool total_size(size_t size, size_t *total)
{
	if ((size > ALLOC_MAX_SIZE) || (size > (SIZE_MAX - sizeof(allocation_header))))
		return false;

	*total = sizeof(allocation_header) + size;
	return true;
}

bool pl_set_allocator(const pl_allocator *allocator)
{
	if (__atomic_load_n(&s_locked, __ATOMIC_ACQUIRE))
		return false;

	if (!allocator) {
		s_allocator = (pl_allocator){
			.struct_size = sizeof(pl_allocator),
			.context = NULL,
			.malloc_fn = default_malloc,
			.realloc_fn = default_realloc,
			.free_fn = default_free,
		};
		return true;
	}

	if ((allocator->struct_size < sizeof(pl_allocator))
		|| !allocator->malloc_fn || !allocator->realloc_fn || !allocator->free_fn)
		return false;

	s_allocator = *allocator;
	return true;
}

void pl_get_allocator_stats(pl_allocator_stats *stats)
{
	if (!stats)
		return;

	size_t current = 0, peak = 0, allocations = 0, failures = 0;

	for (unsigned i = 0; i < ALLOC_STRIPES; i++) {
		current += counter_load(&s_stripes[i].current_bytes);
		peak += counter_load(&s_stripes[i].peak_bytes);
		allocations += counter_load(&s_stripes[i].allocation_count);
		failures += counter_load(&s_stripes[i].failure_count);
	}

	stats->current_bytes = current;
	stats->peak_bytes = peak;
	stats->allocation_count = allocations;
	stats->failure_count = failures;
}

void pl_reset_allocator_peak(void)
{
	for (unsigned i = 0; i < ALLOC_STRIPES; i++)
		__atomic_store_n(&s_stripes[i].peak_bytes,
			counter_load(&s_stripes[i].current_bytes), __ATOMIC_RELAXED);
}

void *tpl_malloc(size_t size)
{
	size_t total;

	// Tested before it is set: the flag only ever goes one way, and an
	// unconditional store put a shared cache line in the path of every
	// allocation in the process to write a value that was already there.

	if (!__atomic_load_n(&s_locked, __ATOMIC_RELAXED))
		__atomic_store_n(&s_locked, 1, __ATOMIC_RELEASE);

	alloc_thread *t = &t_alloc;
	const unsigned account = ALLOC_ACCOUNT_BITS ? t->account : 0;		// none to read where none is kept

	if (!total_size(size, &total) || (account && !account_admits(account, size))) {
		count_failure();
		return NULL;
	}

	allocation_header *header = s_allocator.malloc_fn(s_allocator.context, total);

	if (!header) {
		count_failure();
		return NULL;
	}

	unsigned idx = my_stripe(t);
	alloc_stripe *st = &s_stripes[idx];
	header_set(header, size, idx, account);

	if (account)
		counter_add(&s_accounts[account].bytes, size);

	size_t current = __atomic_add_fetch(&st->current_bytes, size, __ATOMIC_RELAXED);
	counter_add(&st->allocation_count, 1);
	update_peak(st, current);
	return header + 1;
}

void *tpl_calloc(size_t count, size_t size)
{
	if (size && (count > (SIZE_MAX / size))) {
		count_failure();
		return NULL;
	}

	size_t bytes = count * size;
	void *ptr = tpl_malloc(bytes);

	if (ptr)
		memset(ptr, 0, bytes);

	return ptr;
}

void *tpl_realloc(void *ptr, size_t size)
{
	if (!ptr)
		return tpl_malloc(size);

	if (!size) {
		tpl_free(ptr);
		return NULL;
	}

	size_t total;

	if (!total_size(size, &total)) {
		count_failure();
		return NULL;
	}

	allocation_header *old_header = (allocation_header*)ptr - 1;
	size_t old_size = header_size(old_header);
	unsigned idx = header_stripe(old_header);
	const unsigned account = header_account(old_header);

	// A block stays with its account, but grows past the limit only if that is not the one this thread is charging.

	if (account && (size > old_size) && (account == t_alloc.account) && !account_admits(account, size - old_size)) {
		count_failure();
		return NULL;
	}

	allocation_header *header = s_allocator.realloc_fn(s_allocator.context,
		old_header, total);

	if (!header) {
		count_failure();
		return NULL;
	}

	// Stays on the stripe it was first counted against, wherever the
	// block itself ends up and whichever thread is doing the resizing.

	alloc_stripe *st = &s_stripes[idx];
	header_set(header, size, idx, account);
	size_t current;

	if (account) {
		counter_add(&s_accounts[account].bytes, size);
		counter_sub(&s_accounts[account].bytes, old_size);
	}

	if (size >= old_size)
		current = __atomic_add_fetch(&st->current_bytes, size - old_size, __ATOMIC_RELAXED);
	else
		current = __atomic_sub_fetch(&st->current_bytes, old_size - size, __ATOMIC_RELAXED);

	counter_add(&st->allocation_count, 1);
	update_peak(st, current);
	return header + 1;
}

void tpl_free(void *ptr)
{
	if (!ptr)
		return;

	allocation_header *header = (allocation_header*)ptr - 1;
	const size_t size = header_size(header);
	const unsigned account = header_account(header);

	if (account)
		counter_sub(&s_accounts[account].bytes, size);

	counter_sub(&s_stripes[header_stripe(header)].current_bytes, size);
	s_allocator.free_fn(s_allocator.context, header);
}

char *tpl_strdup(const char *src)
{
	size_t len = strlen(src) + 1;
	char *dst = tpl_malloc(len);

	if (dst)
		memcpy(dst, src, len);

	return dst;
}

void pl_free(void *ptr)
{
	tpl_free(ptr);
}

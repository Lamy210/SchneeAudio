/* SchneeAudio recording PoC: SPSC ring buffer (see ring.h).
 *
 * All shared mutable state is _Atomic: slot payload words, slot
 * sequence stamps, and the published positions. The only plain
 * fields are consumer-thread-local (c_read, c_pending) and
 * create-time constants (capacity, bpf). No non-atomic concurrent
 * access exists, so the ring is C11 data-race free by construction
 * (verified with TSan in test/ring_test.c). */
#include "ring.h"

#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
  _Atomic long long seq; /* 2*pos+1 while writing, 2*pos+2 stable, -1 empty */
  _Atomic unsigned long long word; /* packed frame bytes (bpf <= 8) */
} slot_t;

struct schnee_ring {
  slot_t *slots;
  int capacity;
  int bpf;
  _Atomic long long written;       /* producer-owned publish */
  _Atomic long long read_pub;      /* consumer-owned publish */
  _Atomic long long discard_until; /* producer-owned publish */
  _Atomic int stopped;             /* producer stop flag */
  /* Consumer-thread-local state (only consumer thread touches). */
  long long c_read;
  long long c_pending;
};

static _Atomic(schnee_ring_t *) g_default = NULL;

static int min_int(int a, int b) { return a < b ? a : b; }

schnee_ring_t *schnee_ring_create(int capacity_frames, int bytes_per_frame) {
  if (capacity_frames <= 0 || bytes_per_frame <= 0 || bytes_per_frame > 8) return NULL;
  schnee_ring_t *r = (schnee_ring_t *)calloc(1, sizeof(schnee_ring_t));
  if (!r) return NULL;
  r->slots = (slot_t *)calloc((size_t)capacity_frames, sizeof(slot_t));
  if (!r->slots) {
    free(r);
    return NULL;
  }
  for (int i = 0; i < capacity_frames; i++) {
    atomic_store(&r->slots[i].seq, -1);
    atomic_store(&r->slots[i].word, 0);
  }
  r->capacity = capacity_frames;
  r->bpf = bytes_per_frame;
  atomic_store(&r->written, 0);
  atomic_store(&r->read_pub, 0);
  atomic_store(&r->discard_until, 0);
  atomic_store(&r->stopped, 0);
  r->c_read = 0;
  r->c_pending = 0;
  return r;
}

schnee_ring_t *schnee_ring_create_default(int capacity_frames, int bytes_per_frame) {
  schnee_ring_t *r = schnee_ring_create(capacity_frames, bytes_per_frame);
  if (!r) return NULL;
  /* The previous default ring is intentionally NOT freed here
   * (PoC): an in-flight realtime tap callback may still hold it.
   * Product code must refcount handles instead. The leak is bounded
   * by the number of recording sessions in the PoC. */
  schnee_ring_t *old = atomic_exchange(&g_default, r);
  (void)old;
  return r;
}

schnee_ring_t *schnee_ring_default(void) {
  return atomic_load_explicit(&g_default, memory_order_acquire);
}

void schnee_ring_destroy(schnee_ring_t *ring) {
  if (!ring) return;
  schnee_ring_t *cur = atomic_load_explicit(&g_default, memory_order_relaxed);
  if (cur == ring) {
    schnee_ring_t *expected = ring;
    atomic_compare_exchange_strong(&g_default, &expected, NULL);
  }
  free(ring->slots);
  free(ring);
}

void schnee_ring_destroy_default(void) {
  schnee_ring_t *r = atomic_exchange(&g_default, NULL);
  if (r) {
    free(r->slots);
    free(r);
  }
}

int schnee_ring_write(schnee_ring_t *ring, const void *data, int frames) {
  if (!ring || frames <= 0 || !data) return 0;
  if (atomic_load_explicit(&ring->stopped, memory_order_acquire)) return -1;
  long long written_now = atomic_load_explicit(&ring->written, memory_order_relaxed);
  int skip = frames > ring->capacity ? frames - ring->capacity : 0;
  int kept = frames - skip;
  const unsigned char *src = (const unsigned char *)data + (size_t)skip * (size_t)ring->bpf;
  for (int done = 0; done < kept; done++) {
    long long pos = written_now + skip + done;
    slot_t *slot = &ring->slots[pos % ring->capacity];
    unsigned long long packed = 0;
    memcpy(&packed, src + (size_t)done * (size_t)ring->bpf, (size_t)ring->bpf);
    atomic_store_explicit(&slot->seq, 2 * pos + 1, memory_order_relaxed);
    atomic_store_explicit(&slot->word, packed, memory_order_relaxed);
    atomic_thread_fence(memory_order_release);
    atomic_store_explicit(&slot->seq, 2 * pos + 2, memory_order_release);
  }
  long long new_written = written_now + frames;
  atomic_store_explicit(&ring->written, new_written, memory_order_release);

  long long read_snap = atomic_load_explicit(&ring->read_pub, memory_order_acquire);
  long long discard_until = atomic_load_explicit(&ring->discard_until, memory_order_relaxed);
  long long want = new_written - ring->capacity;
  long long base = discard_until > read_snap ? discard_until : read_snap;
  if (want > base) {
    atomic_store_explicit(&ring->discard_until, want, memory_order_release);
    return (int)(want - base);
  }
  return 0;
}

/* Consumer-side start computation: advance c_read past discarded
 * frames, accumulating them into c_pending. */
static long long consumer_start(schnee_ring_t *ring) {
  long long discard = atomic_load_explicit(&ring->discard_until, memory_order_acquire);
  if (discard > ring->c_read) {
    ring->c_pending += discard - ring->c_read;
    ring->c_read = discard;
  }
  return ring->c_read;
}

int schnee_ring_available(schnee_ring_t *ring) {
  if (!ring) return 0;
  long long discard = atomic_load_explicit(&ring->discard_until, memory_order_acquire);
  long long written1 = atomic_load_explicit(&ring->written, memory_order_acquire);
  /* Reload discard after written: narrows the transient window where
   * available overstates by the not-yet-published discard. The value
   * remains an approximate snapshot under concurrent production. */
  discard = atomic_load_explicit(&ring->discard_until, memory_order_acquire);
  long long start = ring->c_read > discard ? ring->c_read : discard;
  (void)written1;
  long long written = atomic_load_explicit(&ring->written, memory_order_acquire);
  long long n = written - start;
  return n > 0 ? (int)n : 0;
}

static int read_frames(schnee_ring_t *ring, void *out, int max_frames, long long *start_out) {
  long long start = consumer_start(ring);
  long long written = atomic_load_explicit(&ring->written, memory_order_acquire);
  long long avail = written - start;
  int want = min_int(max_frames, avail > 0 ? (int)avail : 0);
  if (start_out) *start_out = start;
  if (want <= 0) {
    /* Publish the discard-advanced read position even when nothing
     * was copied, so read_position never goes stale. */
    atomic_store_explicit(&ring->read_pub, ring->c_read, memory_order_release);
    return 0;
  }
  unsigned char *dst = (unsigned char *)out;
  int copied = 0;
  while (copied < want) {
    long long pos = start + copied;
    slot_t *slot = &ring->slots[pos % ring->capacity];
    long long s1 = atomic_load_explicit(&slot->seq, memory_order_acquire);
    if (s1 != 2 * pos + 2) break; /* overwritten or in-flight: stop batch */
    unsigned long long packed = atomic_load_explicit(&slot->word, memory_order_relaxed);
    atomic_thread_fence(memory_order_acquire);
    long long s2 = atomic_load_explicit(&slot->seq, memory_order_acquire);
    if (s2 != s1) break; /* torn read detected: stop before this frame */
    memcpy(dst + (size_t)copied * (size_t)ring->bpf, &packed, (size_t)ring->bpf);
    copied++;
  }
  ring->c_read = start + copied;
  atomic_store_explicit(&ring->read_pub, ring->c_read, memory_order_release);
  return copied;
}

int schnee_ring_read(schnee_ring_t *ring, void *out, int max_frames) {
  if (!ring) return 0;
  return read_frames(ring, out, max_frames, NULL);
}

int schnee_ring_read_snapshot(schnee_ring_t *ring, void *out, int max_frames,
                              long long *start_position, long long *lost) {
  if (!ring) return 0;
  long long start = 0;
  int n = read_frames(ring, out, max_frames, &start);
  long long lost_now = 0;
  if (n > 0) {
    lost_now = ring->c_pending;
    ring->c_pending = 0;
  }
  if (start_position) *start_position = start;
  if (lost) *lost = lost_now;
  return n;
}

long long schnee_ring_take_lost(schnee_ring_t *ring) {
  if (!ring) return 0;
  (void)consumer_start(ring);
  long long v = ring->c_pending;
  ring->c_pending = 0;
  return v;
}

long long schnee_ring_read_position(schnee_ring_t *ring) {
  if (!ring) return 0;
  long long pub = atomic_load_explicit(&ring->read_pub, memory_order_acquire);
  long long discard = atomic_load_explicit(&ring->discard_until, memory_order_acquire);
  long long mine = ring->c_read > discard ? ring->c_read : discard;
  return pub > mine ? pub : mine;
}

void schnee_ring_stop_producer(schnee_ring_t *ring) {
  if (!ring) return;
  atomic_store_explicit(&ring->stopped, 1, memory_order_release);
}

int schnee_ring_bytes_per_frame(schnee_ring_t *ring) {
  return ring ? ring->bpf : 0;
}

int schnee_ring_reset(schnee_ring_t *ring) {
  if (!ring) return 0;
  long long discard = atomic_load_explicit(&ring->discard_until, memory_order_relaxed);
  long long start = ring->c_read > discard ? ring->c_read : discard;
  long long written = atomic_load_explicit(&ring->written, memory_order_relaxed);
  long long avail = written - start;
  int discarded = avail > 0 ? (int)avail : 0;
  for (int i = 0; i < ring->capacity; i++) {
    atomic_store(&ring->slots[i].seq, -1);
    atomic_store(&ring->slots[i].word, 0);
  }
  atomic_store(&ring->written, 0);
  atomic_store(&ring->read_pub, 0);
  atomic_store(&ring->discard_until, 0);
  atomic_store(&ring->stopped, 0); /* reset makes the ring reusable */
  ring->c_read = 0;
  ring->c_pending = 0;
  return discarded;
}

/* SchneeAudio recording PoC: SPSC ring buffer (see ring.h). */
#include "ring.h"

#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
  _Atomic long long seq; /* 2*pos+1 while writing, 2*pos+2 stable */
  unsigned char *data;
} slot_t;

static slot_t *g_slots = NULL;
static int g_capacity = 0;
static int g_bpf = 0;

static _Atomic long long g_written = 0;       /* producer-owned publish */
static _Atomic long long g_read_pub = 0;      /* consumer-owned publish */
static _Atomic long long g_discard_until = 0; /* producer-owned publish */

/* Consumer-thread-local state (only consumer thread touches these). */
static long long c_read = 0;
static long long c_pending_lost = 0;

static int min_int(int a, int b) { return a < b ? a : b; }

void schnee_ring_free(void) {
  if (g_slots) {
    for (int i = 0; i < g_capacity; i++) free(g_slots[i].data);
    free(g_slots);
  }
  g_slots = NULL;
  g_capacity = 0;
  g_bpf = 0;
  atomic_store(&g_written, 0);
  atomic_store(&g_read_pub, 0);
  atomic_store(&g_discard_until, 0);
  c_read = 0;
  c_pending_lost = 0;
}

void schnee_ring_init(int capacity_frames, int bytes_per_frame) {
  schnee_ring_free();
  if (capacity_frames <= 0 || bytes_per_frame <= 0) return;
  g_slots = (slot_t *)calloc((size_t)capacity_frames, sizeof(slot_t));
  if (!g_slots) return;
  /* Publish capacity/bytes-per-frame BEFORE allocating slot data so
   * schnee_ring_free() can clean up a partially built ring on OOM. */
  g_capacity = capacity_frames;
  g_bpf = bytes_per_frame;
  for (int i = 0; i < capacity_frames; i++) {
    g_slots[i].data = (unsigned char *)calloc((size_t)bytes_per_frame, 1);
    if (!g_slots[i].data) {
      schnee_ring_free();
      return;
    }
    atomic_store(&g_slots[i].seq, -1); /* never matches 2*pos+2 */
  }
}

int schnee_ring_write(const void *data, int frames) {
  if (!g_slots || frames <= 0 || !data) return 0;
  long long written_now = atomic_load_explicit(&g_written, memory_order_relaxed);
  int skip = frames > g_capacity ? frames - g_capacity : 0;
  int kept = frames - skip;
  const unsigned char *src = (const unsigned char *)data + (size_t)skip * (size_t)g_bpf;
  int done = 0;
  while (done < kept) {
    long long pos = written_now + skip + done;
    slot_t *slot = &g_slots[pos % g_capacity];
    atomic_store_explicit(&slot->seq, 2 * pos + 1, memory_order_relaxed);
    atomic_thread_fence(memory_order_release);
    memcpy(slot->data, src + (size_t)done * (size_t)g_bpf, (size_t)g_bpf);
    atomic_thread_fence(memory_order_release);
    atomic_store_explicit(&slot->seq, 2 * pos + 2, memory_order_release);
    done++;
  }
  long long new_written = written_now + frames;
  atomic_store_explicit(&g_written, new_written, memory_order_release);

  long long read_snap = atomic_load_explicit(&g_read_pub, memory_order_acquire);
  long long discard_until = atomic_load_explicit(&g_discard_until, memory_order_relaxed);
  long long want = new_written - g_capacity;
  long long base = discard_until > read_snap ? discard_until : read_snap;
  if (want > base) {
    atomic_store_explicit(&g_discard_until, want, memory_order_release);
    return (int)(want - base);
  }
  return 0;
}

/* Consumer-side start computation: advance c_read past discarded
 * frames, accumulating them into c_pending_lost. */
static long long consumer_start(void) {
  long long discard = atomic_load_explicit(&g_discard_until, memory_order_acquire);
  if (discard > c_read) {
    c_pending_lost += discard - c_read;
    c_read = discard;
  }
  return c_read;
}

int schnee_ring_available(void) {
  long long discard = atomic_load_explicit(&g_discard_until, memory_order_acquire);
  long long start = c_read > discard ? c_read : discard;
  long long written = atomic_load_explicit(&g_written, memory_order_acquire);
  long long n = written - start;
  return n > 0 ? (int)n : 0;
}

static int read_frames_locked(void *out, int max_frames, long long *start_out) {
  long long start = consumer_start();
  long long written = atomic_load_explicit(&g_written, memory_order_acquire);
  long long avail = written - start;
  int want = min_int(max_frames, avail > 0 ? (int)avail : 0);
  if (start_out) *start_out = start;
  if (want <= 0) {
    /* Publish the discard-advanced read position even when nothing
     * was copied, so read_position never goes stale. */
    atomic_store_explicit(&g_read_pub, c_read, memory_order_release);
    return 0;
  }
  unsigned char *dst = (unsigned char *)out;
  int copied = 0;
  while (copied < want) {
    long long pos = start + copied;
    slot_t *slot = &g_slots[pos % g_capacity];
    long long s1 = atomic_load_explicit(&slot->seq, memory_order_acquire);
    if (s1 != 2 * pos + 2) {
      /* Producer is rewriting this slot (frame overwritten) or has
       * not finished it: stop here. The frame will be accounted as
       * lost by the discard path once published, or retried on the
       * next read if merely in-flight and not discarded. */
      break;
    }
    memcpy(dst + (size_t)copied * (size_t)g_bpf, slot->data, (size_t)g_bpf);
    atomic_thread_fence(memory_order_acquire);
    long long s2 = atomic_load_explicit(&slot->seq, memory_order_acquire);
    if (s2 != s1) {
      /* Torn read (producer overwrote mid-copy): discard this frame
       * and everything after it in this batch; it will be counted
       * lost via the discard path on the next read. */
      break;
    }
    copied++;
  }
  c_read = start + copied;
  atomic_store_explicit(&g_read_pub, c_read, memory_order_release);
  return copied;
}

int schnee_ring_read(void *out, int max_frames) {
  return read_frames_locked(out, max_frames, NULL);
}

int schnee_ring_read_snapshot(void *out, int max_frames,
                              long long *start_position, long long *lost) {
  long long start = 0;
  int n = read_frames_locked(out, max_frames, &start);
  long long lost_now = 0;
  if (n > 0) {
    lost_now = c_pending_lost;
    c_pending_lost = 0;
  }
  if (start_position) *start_position = start;
  if (lost) *lost = lost_now;
  return n;
}

long long schnee_ring_take_lost(void) {
  /* Fold any newly published discard into the pending count first. */
  (void)consumer_start();
  long long v = c_pending_lost;
  c_pending_lost = 0;
  return v;
}

long long schnee_ring_read_position(void) {
  return atomic_load_explicit(&g_read_pub, memory_order_acquire);
}

int schnee_ring_bytes_per_frame(void) { return g_bpf; }

int schnee_ring_reset(void) {
  long long discard = atomic_load_explicit(&g_discard_until, memory_order_acquire);
  long long start = c_read > discard ? c_read : discard;
  long long written = atomic_load_explicit(&g_written, memory_order_acquire);
  long long avail = written - start;
  int discarded = avail > 0 ? (int)avail : 0;
  atomic_store(&g_written, 0);
  atomic_store(&g_read_pub, 0);
  atomic_store(&g_discard_until, 0);
  c_read = 0;
  c_pending_lost = 0;
  return discarded;
}

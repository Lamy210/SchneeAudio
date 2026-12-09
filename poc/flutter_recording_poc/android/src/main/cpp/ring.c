/* SchneeAudio recording PoC: shared C ring buffer (see ring.h).
 *
 * Thread safety: every public entry point takes a short mutex, so
 * producer/consumer concurrent use is CORRECT for the PoC. This is
 * not realtime-safe for a product producer path (lock held across
 * memcpy); a product ring needs an SPSC lock-free design with
 * release/acquire publication. Do not carry this mutex into product
 * code without an ADR-009 design decision. */
#include "ring.h"

#include <pthread.h>
#include <stdlib.h>
#include <string.h>

static unsigned char *g_storage = NULL;
static int g_capacity = 0;
static int g_bpf = 0;
static long long g_written = 0;
static long long g_read = 0;
static long long g_pending_lost = 0;
static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;

static int min_int(int a, int b) { return a < b ? a : b; }

static void free_locked(void) {
  free(g_storage);
  g_storage = NULL;
  g_capacity = 0;
  g_bpf = 0;
  g_written = 0;
  g_read = 0;
  g_pending_lost = 0;
}

void schnee_ring_free(void) {
  pthread_mutex_lock(&g_lock);
  free_locked();
  pthread_mutex_unlock(&g_lock);
}

void schnee_ring_init(int capacity_frames, int bytes_per_frame) {
  pthread_mutex_lock(&g_lock);
  free_locked();
  if (capacity_frames > 0 && bytes_per_frame > 0) {
    g_storage = (unsigned char *)calloc((size_t)capacity_frames * (size_t)bytes_per_frame, 1);
    if (g_storage) {
      g_capacity = capacity_frames;
      g_bpf = bytes_per_frame;
    }
  }
  pthread_mutex_unlock(&g_lock);
}

int schnee_ring_write(const void *data, int frames) {
  pthread_mutex_lock(&g_lock);
  int lost = 0;
  if (g_storage && frames > 0 && data) {
    int skip = frames > g_capacity ? frames - g_capacity : 0;
    int kept = frames - skip;
    const unsigned char *src = (const unsigned char *)data + (size_t)skip * (size_t)g_bpf;
    int done = 0;
    while (done < kept) {
      long long abs_pos = g_written + skip + done;
      int slot = (int)(abs_pos % g_capacity);
      int chunk = min_int(kept - done, g_capacity - slot);
      memcpy(g_storage + (size_t)slot * (size_t)g_bpf, src + (size_t)done * (size_t)g_bpf,
             (size_t)chunk * (size_t)g_bpf);
      done += chunk;
    }
    g_written += frames;
    long long unread = g_written - g_read;
    if (unread > g_capacity) {
      lost = (int)(unread - g_capacity);
      g_read += lost;
      g_pending_lost += lost;
    }
  }
  pthread_mutex_unlock(&g_lock);
  return lost;
}

int schnee_ring_available(void) {
  pthread_mutex_lock(&g_lock);
  long long n = g_written - g_read;
  pthread_mutex_unlock(&g_lock);
  return n > 0 ? (int)n : 0;
}

static int read_locked(void *out, int max_frames) {
  if (!g_storage || max_frames <= 0) return 0;
  long long avail = g_written - g_read;
  int n = min_int(max_frames, avail > 0 ? (int)avail : 0);
  if (n == 0) return 0;
  unsigned char *dst = (unsigned char *)out;
  int done = 0;
  while (done < n) {
    int slot = (int)((g_read + done) % g_capacity);
    int chunk = min_int(n - done, g_capacity - slot);
    memcpy(dst + (size_t)done * (size_t)g_bpf,
           g_storage + (size_t)slot * (size_t)g_bpf,
           (size_t)chunk * (size_t)g_bpf);
    done += chunk;
  }
  g_read += n;
  return n;
}

int schnee_ring_read(void *out, int max_frames) {
  pthread_mutex_lock(&g_lock);
  int n = read_locked(out, max_frames);
  pthread_mutex_unlock(&g_lock);
  return n;
}

int schnee_ring_read_snapshot(void *out, int max_frames,
                              long long *start_position, long long *lost) {
  pthread_mutex_lock(&g_lock);
  long long start = g_read;
  int n = read_locked(out, max_frames);
  long long lost_now = 0;
  if (n > 0) {
    lost_now = g_pending_lost;
    g_pending_lost = 0;
  }
  pthread_mutex_unlock(&g_lock);
  if (start_position) *start_position = start;
  if (lost) *lost = lost_now;
  return n;
}

long long schnee_ring_take_lost(void) {
  pthread_mutex_lock(&g_lock);
  long long v = g_pending_lost;
  g_pending_lost = 0;
  pthread_mutex_unlock(&g_lock);
  return v;
}

long long schnee_ring_read_position(void) {
  pthread_mutex_lock(&g_lock);
  long long v = g_read;
  pthread_mutex_unlock(&g_lock);
  return v;
}

int schnee_ring_bytes_per_frame(void) {
  pthread_mutex_lock(&g_lock);
  int v = g_bpf;
  pthread_mutex_unlock(&g_lock);
  return v;
}

int schnee_ring_reset(void) {
  pthread_mutex_lock(&g_lock);
  long long avail = g_written - g_read;
  int discarded = avail > 0 ? (int)avail : 0;
  g_written = 0;
  g_read = 0;
  g_pending_lost = 0;
  pthread_mutex_unlock(&g_lock);
  return discarded;
}

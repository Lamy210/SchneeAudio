/* SPSC ring tests: deterministic semantics + concurrent stress.
 *
 * Build (host):
 *   clang -std=c11 -O1 -g -pthread [-fsanitize=address|thread|undefined]
 *     ring.c ring_test.c -o ring_test
 * Run: ./ring_test   (exit 0 = PASS)
 */
#include "../ring.h"

#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

static const int TOTAL = 300000;
static const int BPF = 4;

static int test_discard_return_value(void) {
  schnee_ring_t *ring = schnee_ring_create(4, BPF);
  if (!ring) { printf("FAIL create\n"); return 1; }
  unsigned char buf[8 * BPF];
  for (int i = 0; i < 8; i++) { int32_t v = i; memcpy(buf + i * BPF, &v, 4); }
  schnee_ring_write(ring, buf, 4); /* frames 0..3 */
  unsigned char drainbuf[4 * BPF];
  int n = schnee_ring_read(ring, drainbuf, 4);
  if (n != 4) { printf("FAIL setup drain n=%d\n", n); return 1; }
  /* Frames 4..11 (values 4..11) into capacity 4: stored 8..11,
   * lost 4..7 (4 frames). The write return must count ONLY those 4,
   * not delivered 0..3. */
  for (int i = 0; i < 8; i++) { int32_t v = 4 + i; memcpy(buf + i * BPF, &v, 4); }
  int lost = schnee_ring_write(ring, buf, 8);
  if (lost != 4) { printf("FAIL discard return=%d want 4\n", lost); return 1; }
  long long start = -1, lost_snap = -1;
  unsigned char out[4 * BPF];
  int m = schnee_ring_read_snapshot(ring, out, 4, &start, &lost_snap);
  if (m != 4 || start != 8 || lost_snap != 4) {
    printf("FAIL snapshot m=%d start=%lld lost=%lld\n", m, start, lost_snap);
    return 1;
  }
  for (int i = 0; i < 4; i++) {
    int32_t v;
    memcpy(&v, out + i * BPF, 4);
    if (v != 8 + i) { printf("FAIL frame %d value %d\n", i, v); return 1; }
  }
  printf("discard-return regression: PASS\n");
  schnee_ring_destroy(ring);
  return 0;
}

static int test_stop_semantics(void) {
  schnee_ring_t *ring = schnee_ring_create(16, BPF);
  if (!ring) return 1;
  unsigned char buf[4 * BPF];
  for (int i = 0; i < 4; i++) { int32_t v = 100 + i; memcpy(buf + i * BPF, &v, 4); }
  if (schnee_ring_write(ring, buf, 4) != 0) { printf("FAIL stop-test setup\n"); return 1; }
  schnee_ring_stop_producer(ring);
  if (schnee_ring_write(ring, buf, 1) != -1) {
    printf("FAIL write after stop must return -1\n");
    return 1;
  }
  unsigned char out[4 * BPF];
  long long start = -1, lost = -1;
  int n = schnee_ring_read_snapshot(ring, out, 4, &start, &lost);
  if (n != 4 || start != 0 || lost != 0) {
    printf("FAIL drain-after-stop n=%d start=%lld lost=%lld\n", n, start, lost);
    return 1;
  }
  printf("stop semantics: PASS\n");
  schnee_ring_destroy(ring);
  return 0;
}

static int test_create_invalid_args(void) {
  if (schnee_ring_create(0, BPF) != NULL ||
      schnee_ring_create(-4, BPF) != NULL ||
      schnee_ring_create(16, 0) != NULL ||
      schnee_ring_create(16, 9) != NULL) {
    printf("FAIL invalid create args must return NULL\n");
    return 1;
  }
  printf("create invalid args: PASS\n");
  return 0;
}

static int test_zero_snapshot_keeps_pending(void) {
  schnee_ring_t *ring = schnee_ring_create(4, BPF);
  if (!ring) return 1;
  unsigned char buf[6 * BPF];
  for (int i = 0; i < 6; i++) { int32_t v = i; memcpy(buf + i * BPF, &v, 4); }
  schnee_ring_write(ring, buf, 6); /* frames 0..5, lost 0..1 (2 frames) */
  unsigned char sink[1];
  long long start0 = -1, lost0 = -1;
  int n0 = schnee_ring_read_snapshot(ring, sink, 0, &start0, &lost0);
  if (n0 != 0) { printf("FAIL zero snapshot n=%d\n", n0); return 1; }
  /* The loss must still be pending after the 0-frame snapshot. */
  long long pending = schnee_ring_take_lost(ring);
  if (pending != 2) {
    printf("FAIL pending lost after zero snapshot=%lld want 2\n", pending);
    return 1;
  }
  printf("zero-frame snapshot keeps pending lost: PASS\n");
  schnee_ring_destroy(ring);
  return 0;
}

static int test_reset_after_stop(void) {
  schnee_ring_t *ring = schnee_ring_create(16, BPF);
  if (!ring) return 1;
  unsigned char buf[2 * BPF];
  for (int i = 0; i < 2; i++) { int32_t v = i; memcpy(buf + i * BPF, &v, 4); }
  schnee_ring_write(ring, buf, 2);
  schnee_ring_stop_producer(ring);
  if (schnee_ring_write(ring, buf, 1) != -1) {
    printf("FAIL write before reset must be -1\n");
    return 1;
  }
  int discarded = schnee_ring_reset(ring);
  if (discarded != 2) {
    printf("FAIL reset discarded=%d want 2\n", discarded);
    return 1;
  }
  if (schnee_ring_write(ring, buf, 2) != 0) {
    printf("FAIL write after reset must succeed\n");
    return 1;
  }
  unsigned char out[2 * BPF];
  long long start = -1, lost = -1;
  int n = schnee_ring_read_snapshot(ring, out, 2, &start, &lost);
  if (n != 2 || start != 0 || lost != 0) {
    printf("FAIL reset drain n=%d start=%lld lost=%lld\n", n, start, lost);
    return 1;
  }
  printf("reset-after-stop reuse: PASS\n");
  schnee_ring_destroy(ring);
  return 0;
}

static int test_oversized_single_write(void) {
  schnee_ring_t *ring = schnee_ring_create(4, BPF);
  if (!ring) return 1;
  unsigned char buf[10 * BPF];
  for (int i = 0; i < 10; i++) { int32_t v = i; memcpy(buf + i * BPF, &v, 4); }
  int lost = schnee_ring_write(ring, buf, 10);
  if (lost != 6) { printf("FAIL oversized return=%d want 6\n", lost); return 1; }
  unsigned char out[4 * BPF];
  long long start = -1, lost_snap = -1;
  int n = schnee_ring_read_snapshot(ring, out, 4, &start, &lost_snap);
  if (n != 4 || start != 6 || lost_snap != 6) {
    printf("FAIL oversized snapshot n=%d start=%lld lost=%lld\n", n, start, lost_snap);
    return 1;
  }
  if (schnee_ring_take_lost(ring) != 0) {
    printf("FAIL take_lost after snapshot must be 0 (exactly once)\n");
    return 1;
  }
  printf("oversized single write + exactly-once lost: PASS\n");
  schnee_ring_destroy(ring);
  return 0;
}

static int test_bpf_varied(void) {
  const int bpfs[] = {1, 2, 3, 8};
  for (int k = 0; k < 4; k++) {
    int bpf = bpfs[k];
    schnee_ring_t *ring = schnee_ring_create(16, bpf);
    if (!ring) { printf("FAIL create bpf=%d\n", bpf); return 1; }
    unsigned char buf[3 * 8];
    for (int i = 0; i < 3 * bpf; i++) buf[i] = (unsigned char)(0xA0 + i);
    if (schnee_ring_write(ring, buf, 3) != 0) {
      printf("FAIL write bpf=%d\n", bpf);
      return 1;
    }
    unsigned char out[3 * 8];
    long long start = -1, lost = -1;
    int n = schnee_ring_read_snapshot(ring, out, 3, &start, &lost);
    if (n != 3 || memcmp(out, buf, (size_t)(3 * bpf)) != 0) {
      printf("FAIL bpf=%d data round-trip\n", bpf);
      return 1;
    }
    schnee_ring_destroy(ring);
  }
  printf("varied bytes-per-frame (1/2/3/8): PASS\n");
  return 0;
}

static int g_total = 300000;

static void *producer(void *arg) {
  schnee_ring_t *ring = (schnee_ring_t *)arg;
  unsigned char frame[BPF];
  for (int i = 0; i < g_total; i++) {
    int32_t v = i;
    memcpy(frame, &v, BPF);
    schnee_ring_write(ring, frame, 1);
  }
  return NULL;
}

static int g_capacity = 4096;

static int test_stress(void) {
  schnee_ring_t *ring = schnee_ring_create(g_capacity, BPF);
  if (!ring) return 1;
  pthread_t prod;
  if (pthread_create(&prod, NULL, producer, ring) != 0) return 2;

  long long delivered = 0;
  long long lost = 0;
  int32_t last = -1;
  int errors = 0;
  unsigned char buf[64 * BPF];
  while (delivered + lost < g_total) {
    long long start = -1, lost_now = 0;
    int n = schnee_ring_read_snapshot(ring, buf, 64, &start, &lost_now);
    lost += lost_now;
    if (n == 0) {
      struct timespec ts = {0, 100000};
      nanosleep(&ts, NULL);
      continue;
    }
    /* lost already includes lost_now, and the snapshot start is the
     * first delivered frame after those discards: it must equal
     * delivered + lost exactly (single-identity check). */
    if (start != delivered + lost) {
      errors++;
    }
    for (int i = 0; i < n; i++) {
      int32_t v;
      memcpy(&v, buf + (size_t)i * BPF, 4);
      if (v <= last) errors++;
      if (v != start + i) errors++;
      last = v;
      delivered++;
    }
  }
  pthread_join(prod, NULL);
  lost += schnee_ring_take_lost(ring);
  printf("delivered=%lld lost=%lld errors=%d last=%d\n", delivered, lost, errors, last);
  if (errors != 0) { printf("FAIL order/integrity\n"); return 1; }
  if (delivered + lost != g_total) { printf("FAIL accounting\n"); return 1; }
  printf("stress: PASS\n");
  schnee_ring_destroy(ring);
  return 0;
}

int main(void) {
  if (test_discard_return_value() != 0) return 1;
  if (test_stop_semantics() != 0) return 1;
  if (test_create_invalid_args() != 0) return 1;
  if (test_zero_snapshot_keeps_pending() != 0) return 1;
  if (test_reset_after_stop() != 0) return 1;
  if (test_oversized_single_write() != 0) return 1;
  if (test_bpf_varied() != 0) return 1;
  if (test_stress() != 0) return 1;
  /* Long-run: 3M frames through a 64-frame ring (loss-dominated). */
  g_total = 3000000;
  g_capacity = 64;
  if (test_stress() != 0) return 1;
  printf("long stress (3M frames, cap 64): PASS\n");
  return 0;
}

/* SPSC ring stress test: one producer thread, one consumer thread.
 * Frames carry their absolute index; the consumer verifies it sees a
 * strictly increasing subsequence and that delivered+lost+buffered
 * == written at quiescence. Build (host):
 *   clang -std=c11 -O1 -g -pthread ring.c ring_test.c -o ring_test
 *   (optionally with -fsanitize=address,thread)
 */
#include "../ring.h"

#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const int TOTAL = 300000;
static const int BPF = 4;

static void *producer(void *arg) {
  (void)arg;
  unsigned char frame[4];
  for (int i = 0; i < TOTAL; i++) {
    int32_t v = i;
    memcpy(frame, &v, 4);
    schnee_ring_write(frame, 1);
  }
  return NULL;
}

static int test_discard_return_value(void) {
  /* Regression: write() return must count only frames discarded by
   * THIS write, excluding already-delivered positions. */
  schnee_ring_init(4, BPF);
  unsigned char buf[8 * BPF];
  for (int i = 0; i < 8; i++) { int32_t v = i; memcpy(buf + i * BPF, &v, 4); }
  schnee_ring_write(buf, 4); /* frames 0..3 */
  unsigned char drainbuf[4 * BPF];
  int n = schnee_ring_read(drainbuf, 4);
  if (n != 4) { printf("FAIL setup drain n=%d\n", n); return 1; }
  int lost = schnee_ring_write(buf, 8); /* frames 4..11, cap 4 */
  if (lost != 4) { printf("FAIL discard return=%d want 4\n", lost); return 1; }
  printf("discard-return regression: PASS\n");
  schnee_ring_free();
  return 0;
}

int main(void) {
  if (test_discard_return_value() != 0) return 1;
  schnee_ring_init(4096, BPF);
  pthread_t prod;
  if (pthread_create(&prod, NULL, producer, NULL) != 0) return 2;

  long long delivered = 0;
  long long lost = 0;
  int32_t last = -1;
  int errors = 0;
  unsigned char buf[64 * BPF];
  /* Producer may still be running; drain until TOTAL accounted. */
  while (delivered + lost < TOTAL) {
    long long start = -1, lost_now = 0;
    int n = schnee_ring_read_snapshot(buf, 64, &start, &lost_now);
    lost += lost_now;
    if (n == 0) {
      struct timespec ts = {0, 100000};
      nanosleep(&ts, NULL);
      continue;
    }
    if (start != delivered + lost - lost_now) {
      /* start must equal previous delivered+lost */
      if (start != delivered + lost) errors++;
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
  long long tail_lost = schnee_ring_take_lost();
  lost += tail_lost;
  printf("delivered=%lld lost=%lld errors=%d last=%d\n", delivered, lost, errors, last);
  if (errors != 0) { printf("FAIL order/integrity\n"); return 1; }
  if (delivered + lost != TOTAL) { printf("FAIL accounting\n"); return 1; }
  printf("PASS\n");
  schnee_ring_free();
  return 0;
}

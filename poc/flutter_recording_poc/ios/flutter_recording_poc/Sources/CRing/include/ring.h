/* SchneeAudio recording PoC: shared C ring buffer (SPSC, handle-based).
 *
 * Threading contract (ADR-009 producer/consumer split):
 * - Exactly ONE producer thread may call schnee_ring_write.
 * - Exactly ONE consumer thread may call schnee_ring_read_snapshot,
 *   schnee_ring_read, schnee_ring_take_lost, schnee_ring_available
 *   and schnee_ring_read_position.
 * - schnee_ring_create / schnee_ring_reset / schnee_ring_destroy /
 *   schnee_ring_stop_producer are quiescent-only (no concurrent
 *   producer/consumer activity, INCLUDING no concurrent drain via
 *   a previously fetched default handle) EXCEPT stop_producer,
 *   which is designed to be called while the producer may be
 *   active: after stop, subsequent writes return -1 (writes with
 *   frames<=0 or NULL data still return 0) and the consumer can
 *   drain what remains. schnee_ring_reset also clears the stopped
 *   flag, making the ring reusable after re-init of positions.
 * - schnee_ring_default() returns the process-wide default session
 *   handle (set by schnee_ring_create_default / destroy_default).
 *   The PoC plugins use exactly one default session per process;
 *   the handle API itself supports multiple independent rings.
 *
 * Synchronization: slot payloads are _Atomic uint64_t words (frames
 * are at most 8 bytes: PCM16 mono/stereo, Float32 mono/stereo), so
 * there is no non-atomic concurrent access anywhere (C11 data-race
 * free). A per-slot sequence stamp (odd = being written,
 * even = stable, value encodes the absolute frame position)
 * detects frames overwritten before the consumer read them; such
 * frames are counted lost, never delivered torn.
 *
 * Loss accounting is consumer-side and exact at quiescence:
 * written = delivered + lost + buffered. The write return value
 * (producer-side discard estimate) is notification-level only; the
 * snapshot lost output is authoritative (ADR-010 loss authority).
 *
 * Semantics mirror packages/schnee_audio_core PcmRingBuffer:
 * absolute positions, unread overwritten frames counted as lost,
 * pending loss reported exactly once by a non-empty snapshot read.
 */
#ifndef SCHNEE_POC_RING_H
#define SCHNEE_POC_RING_H

#ifdef __cplusplus
extern "C" {
#endif

typedef struct schnee_ring schnee_ring_t;

/* Creates a ring. capacity_frames > 0, 1 <= bytes_per_frame <= 8.
 * Returns NULL on invalid arguments or OOM. */
schnee_ring_t *schnee_ring_create(int capacity_frames, int bytes_per_frame);

/* Creates a ring and installs it as the process-wide default session
 * (destroying any previous default). Same validation as create. */
schnee_ring_t *schnee_ring_create_default(int capacity_frames, int bytes_per_frame);

/* The current default session handle, or NULL if none. */
schnee_ring_t *schnee_ring_default(void);

/* Quiescent-only: destroys the ring (and clears the default slot if
 * it pointed at this handle). NULL-safe. */
void schnee_ring_destroy(schnee_ring_t *ring);

/* Quiescent-only: destroys the default session if present. */
void schnee_ring_destroy_default(void);

/* Producer thread only. Writes whole frames. Returns frames newly
 * discarded (overwritten unread) by this write (notification-level),
 * or -1 after schnee_ring_stop_producer. */
int schnee_ring_write(schnee_ring_t *ring, const void *data, int frames);

/* Consumer thread only. Frames currently readable. */
int schnee_ring_available(schnee_ring_t *ring);

/* Consumer thread only. Atomic snapshot drain: reads up to
 * max_frames and (if non-NULL) stores the start position and the
 * pending lost count belonging to THIS drain. A drain that copies
 * zero frames does not consume pending loss. Returns frames. */
int schnee_ring_read_snapshot(schnee_ring_t *ring, void *out, int max_frames,
                              long long *start_position, long long *lost);

/* Consumer thread only. Drain without loss attribution (pending
 * loss is retained for take_lost / the next snapshot). */
int schnee_ring_read(schnee_ring_t *ring, void *out, int max_frames);

/* Consumer thread only. Returns and clears pending lost count. */
long long schnee_ring_take_lost(schnee_ring_t *ring);

/* Consumer thread only. Absolute position of the next unread frame. */
long long schnee_ring_read_position(schnee_ring_t *ring);

/* Stops the producer: subsequent writes return -1. Safe to call
 * while the producer is active (atomic flag). The consumer may
 * drain the remaining buffered frames afterwards. */
void schnee_ring_stop_producer(schnee_ring_t *ring);

/* Quiescent-only. Bytes per frame configured at create (0 if none). */
int schnee_ring_bytes_per_frame(schnee_ring_t *ring);

/* Quiescent-only. Discard buffered data, reset absolute positions
 * to 0, clear pending loss. Returns discarded frames. */
int schnee_ring_reset(schnee_ring_t *ring);

#ifdef __cplusplus
}
#endif

#endif /* SCHNEE_POC_RING_H */

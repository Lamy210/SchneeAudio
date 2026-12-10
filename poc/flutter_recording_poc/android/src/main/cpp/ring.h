/* SchneeAudio recording PoC: shared C ring buffer (SPSC).
 *
 * Threading contract (ADR-009 producer/consumer split):
 * - Exactly ONE producer thread may call schnee_ring_write.
 * - Exactly ONE consumer thread may call schnee_ring_read,
 *   schnee_ring_read_snapshot, schnee_ring_take_lost,
 *   schnee_ring_read_position and schnee_ring_available.
 * - schnee_ring_init / schnee_ring_reset / schnee_ring_free and
 *   schnee_ring_bytes_per_frame are quiescent-only (no concurrent
 *   producer/consumer activity) — call them from setup/teardown.
 *
 * Synchronization: position publication uses C11 atomics with
 * release/acquire ordering (producer publishes g_written after
 * filling slots; consumer acquires it before reading). Each slot is
 * seqlock-protected (odd=being written, even=stable, value encodes
 * the absolute frame position): a consumer that finds a mismatched
 * stamp knows the frame was overwritten and counts it lost instead
 * of accepting torn data. Loss accounting is consumer-side and
 * exact at quiescence: written = delivered + lost + buffered.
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

/* (Re)initialize with the given capacity. Quiescent-only. */
void schnee_ring_init(int capacity_frames, int bytes_per_frame);

/* Producer thread only. Write whole frames. Returns frames newly
 * discarded (overwritten unread) by this write (notification-level
 * accounting; the consumer-side loss count is authoritative). */
int schnee_ring_write(const void *data, int frames);

/* Consumer thread only. Frames currently readable. */
int schnee_ring_available(void);

/* Consumer thread only. Drain up to max_frames into out. Returns
 * frames drained. Pending loss is NOT consumed by this call; use
 * read_snapshot for atomic attribution. */
int schnee_ring_read(void *out, int max_frames);

/* Consumer thread only. Atomic snapshot drain: reads up to
 * max_frames and (if non-NULL) stores the start position and the
 * pending lost count belonging to THIS drain. A zero-frame drain
 * does not consume pending loss. Returns frames drained. */
int schnee_ring_read_snapshot(void *out, int max_frames,
                              long long *start_position, long long *lost);

/* Consumer thread only. Returns and clears pending lost count. */
long long schnee_ring_take_lost(void);

/* Consumer thread only. Absolute position of the next unread frame. */
long long schnee_ring_read_position(void);

/* Quiescent-only. Bytes per frame configured at init (0 if none). */
int schnee_ring_bytes_per_frame(void);

/* Quiescent-only. Discard buffered data, reset absolute positions
 * to 0, clear pending loss. Returns discarded frames. */
int schnee_ring_reset(void);

/* Quiescent-only. */
void schnee_ring_free(void);

#ifdef __cplusplus
}
#endif

#endif /* SCHNEE_POC_RING_H */

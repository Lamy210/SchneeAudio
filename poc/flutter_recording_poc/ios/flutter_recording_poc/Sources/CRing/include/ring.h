/* SchneeAudio recording PoC: shared C ring buffer.
 * Semantics mirror packages/schnee_audio_core PcmRingBuffer:
 * absolute positions, unread overwritten frames counted as lost,
 * pending loss reported exactly once by the next non-empty read. */
#ifndef SCHNEE_POC_RING_H
#define SCHNEE_POC_RING_H

#ifdef __cplusplus
extern "C" {
#endif

/* (Re)initialize with the given capacity. Frees any previous buffer. */
void schnee_ring_init(int capacity_frames, int bytes_per_frame);

/* Write whole frames. Returns frames lost by this write
 * (previously unread data overwritten, incl. oversized tail). */
int schnee_ring_write(const void *data, int frames);

/* Frames currently readable. */
int schnee_ring_available(void);

/* Drain up to max_frames into out. Returns frames drained.
 * Lost frames since the previous non-empty drain are reported by
 * schnee_ring_take_lost() (call it right after a successful read). */
int schnee_ring_read(void *out, int max_frames);

/* Returns and clears pending lost count. */
long long schnee_ring_take_lost(void);

/* Absolute position of the next unread frame. */
long long schnee_ring_read_position(void);

/* Bytes per frame configured at init (0 if uninitialized). */
int schnee_ring_bytes_per_frame(void);

/* Atomic snapshot drain: reads up to max_frames, and (if non-NULL)
 * stores the start position and the pending lost count that belong
 * to THIS drain, so a concurrent producer cannot skew attribution.
 * A zero-frame drain does not consume pending loss. Returns frames. */
int schnee_ring_read_snapshot(void *out, int max_frames,
                              long long *start_position, long long *lost);

/* Discard buffered data, reset absolute positions to 0, clear
 * pending loss. Returns discarded frames. */
int schnee_ring_reset(void);

void schnee_ring_free(void);

#ifdef __cplusplus
}
#endif

#endif /* SCHNEE_POC_RING_H */

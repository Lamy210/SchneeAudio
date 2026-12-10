#include <jni.h>
#include "ring.h"

/* Kotlin: external fun nativeEnqueue(buf: ByteBuffer, len: Int): Int */
JNIEXPORT jint JNICALL
Java_com_example_flutter_1recording_1poc_FlutterRecordingPocPlugin_nativeEnqueue(
    JNIEnv *env, jobject thiz, jobject buffer, jint len) {
  (void)thiz;
  void *addr = (*env)->GetDirectBufferAddress(env, buffer);
  schnee_ring_t *ring = schnee_ring_default();
  if (!addr || !ring || len <= 0) return 0;
  /* Frame size comes from the ring configuration (set by nativeInit
   * from the Kotlin side), never a hardcoded constant: a mismatch
   * here over-reads the Java buffer for stereo. */
  int bpf = schnee_ring_bytes_per_frame(ring);
  if (bpf <= 0 || len % bpf != 0) return 0;
  return schnee_ring_write(ring, addr, len / bpf);
}

JNIEXPORT void JNICALL
Java_com_example_flutter_1recording_1poc_FlutterRecordingPocPlugin_nativeInit(
    JNIEnv *env, jobject thiz, jint capacity_frames, jint bytes_per_frame) {
  (void)env; (void)thiz;
  /* Quiescent-only: Kotlin stops/joins the producer thread before
   * the next start, so replacing the default handle is safe here. */
  schnee_ring_create_default(capacity_frames, bytes_per_frame);
}

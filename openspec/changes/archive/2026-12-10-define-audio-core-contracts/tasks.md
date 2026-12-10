# Tasks

## 1. Contract specification

- [x] 1.1 Write `docs/design/core-contracts.md` specifying PCM/AudioFrame types, TimeMap structure, buffer ownership, error hierarchy, cancellation, and the serial processing graph interface

## 2. Dart contract skeleton

- [x] 2.1 Add `packages/schnee_audio_core/lib/src/contracts.dart` with the abstract types, records, and enums corresponding to the specification (no implementation logic)
- [x] 2.2 Add `packages/schnee_audio_core/lib/src/pipeline_types.dart` (Section 8/9 types: SpeakerResult, ChunkPlan, VadSegment, ExternalSegment, AlignedSegment, OverlapInfo, ProcessingMetrics)
- [x] 2.3 Add `packages/schnee_audio_core/lib/src/bounded_queue.dart` (InMemoryBoundedQueue with drop policies and drop notification, SimpleCancellationToken)
- [x] 2.4 Add `packages/schnee_audio_core/pubspec.yaml` (Dart SDK constraint only, no third-party dependencies) and strict `analysis_options.yaml`

## 3. Tests and verification

- [x] 3.1 Add contract, pipeline-type, and bounded-queue tests under `packages/schnee_audio_core/test/`
- [x] 3.2 Run `dart analyze` in `packages/schnee_audio_core` with no issues reported
- [x] 3.3 Run `dart test` in `packages/schnee_audio_core` passing, including construction-time rejection of negative `TimeMap.resamplerDelaySamples` and overlapping / unsorted TimeMap entries with `FormatMismatchError`

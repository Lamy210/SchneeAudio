/// SchneeAudio Core - Data contracts, types, and execution contracts.
///
/// This library provides the foundational abstractions for the SchneeAudio SDK.
/// All packages depend on these contracts. Pure-Dart pipeline logic that
/// operates only on these contracts (compaction planning, TimeMap
/// restoration, alignment, chunking, speaker integration) also lives here;
/// it performs no I/O and depends on no third-party package.
library;

export 'src/alignment/alignment.dart';
export 'src/alignment/speaker_integration.dart';
export 'src/bounded_queue.dart';
export 'src/compaction/chunking.dart';
export 'src/compaction/compaction.dart';
export 'src/compaction/segmentation.dart';
export 'src/contracts.dart';
export 'src/pipeline_types.dart';
export 'src/recording/recording_session.dart';
export 'src/resource_governor.dart';
export 'src/recording/ring_buffer.dart';
export 'src/timeline/time_map_restore.dart';

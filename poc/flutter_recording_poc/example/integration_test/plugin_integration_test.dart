// PoC integration smoke test (requires a device/emulator; NOT_RUN in
// CI hosts without Android SDK or iOS simulator audio).
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:flutter_recording_poc/flutter_recording_poc.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('channel-mode start/stop smoke', (WidgetTester tester) async {
    final client = RecordingPocClient();
    final started = await client.start(mode: DrainMode.channel);
    expect(started['mode'], 'channel');
    await client.stop();
  });
}

import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_recording_poc_example/main.dart';

void main() {
  testWidgets('eval app shows controls and stats', (tester) async {
    await tester.pumpWidget(const MyApp());
    expect(find.text('SchneeAudio device-eval (PoC)'), findsOneWidget);
    expect(find.text('Start'), findsOneWidget);
    expect(find.text('Export'), findsOneWidget);
    expect(find.textContaining('Lost frames'), findsOneWidget);
  });
}

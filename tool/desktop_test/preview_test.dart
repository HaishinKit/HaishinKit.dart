import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haishin_kit/haishin_kit.dart';

void main() {
  HaishinKitDesktop.registerWith();

  testWidgets(
    'desktop preview handles missing frames and session replacement',
    (tester) async {
      const url = 'rtmp://127.0.0.1/live/preview';
      const channel = MethodChannel('com.haishinkit/desktop_texture');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final publisher = (await tester.runAsync(
        () => StreamSession.create(url, StreamSessionMode.publish),
      ))!;
      addTearDown(publisher.dispose);
      final player = (await tester.runAsync(
        () => StreamSession.create(url, StreamSessionMode.playback),
      ))!;
      addTearDown(player.dispose);
      for (final session in [publisher, player]) {
        for (final (gravity, fit) in [
          (VideoGravity.resize, BoxFit.fill),
          (VideoGravity.resizeAspect, BoxFit.contain),
          (VideoGravity.resizeAspectFill, BoxFit.cover),
        ]) {
          await tester.pumpWidget(
            StreamSessionView(session, videoGravity: gravity),
          );
          await tester.pump(const Duration(milliseconds: 40));
          final image = tester.widget<RawImage>(find.byType(RawImage));
          expect(image.fit, fit);
          expect(image.image, isNull);
          expect(find.byType(Texture), findsNothing);
        }
      }
      await tester.pumpWidget(const StreamSessionView(null));
      await tester.pumpAndSettle();
      expect(find.byType(RawImage), findsNothing);
    },
  );
}

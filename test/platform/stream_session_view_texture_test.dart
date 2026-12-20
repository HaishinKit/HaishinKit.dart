import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haishin_kit/haishin_kit.dart';
import 'package:haishin_kit/src/haishin_kit/method_channel_haishin_kit.dart';

void main() {
  testWidgets('ignores a pending resize after disposal', (tester) async {
    await tester.pumpWidget(const StreamSessionViewTexture(null));
    await tester.pumpAndSettle();

    tester.binding.handleMetricsChanged();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('ignores a pending gravity change after disposal', (
    tester,
  ) async {
    await tester.pumpWidget(const StreamSessionViewTexture(null));
    await tester.pumpAndSettle();

    // Run didUpdateWidget without flushing its post-frame callback.
    final element = tester.element(find.byType(StreamSessionViewTexture));
    element.owner!.buildScope(element, () {
      element.update(
        const StreamSessionViewTexture(null, videoGravity: VideoGravity.resize),
      );
    });
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  Future<StreamSession> createPlaybackSession(
    WidgetTester tester,
    List<Map<String, dynamic>> updates,
  ) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      MethodChannelHaishinKit.channel,
      (call) async {
        if (call.method == 'newSession') return 1;
        // Android creates the texture ID on the first size update.
        if (call.method == 'StreamSession#registerTexture') return null;
        if (call.method == 'StreamSession#updateTexture') {
          final snapshot = jsonDecode(call.arguments['value'] as String);
          updates.add(snapshot as Map<String, dynamic>);
          return 7;
        }
        return null;
      },
    );
    return StreamSession.create(
      'rtmp://example.com/live/test',
      StreamSessionMode.playback,
    );
  }

  testWidgets('skips texture updates before layout', (tester) async {
    final updates = <Map<String, dynamic>>[];
    final session = await createPlaybackSession(tester, updates);
    await tester.pumpWidget(
      StreamSessionViewTexture(session),
      phase: EnginePhase.build,
    );
    final box = tester.renderObject<RenderBox>(
      find.byType(StreamSessionViewTexture),
    );
    expect(box.hasSize, isFalse);
    expect(tester.takeException(), isNull);
    expect(updates, isEmpty);

    tester.binding.handleMetricsChanged();
    await tester.pumpAndSettle();
    expect(updates.single['videoGravity'], 'resizeAspect');
    expect(tester.widget<Texture>(find.byType(Texture)).textureId, 7);
    await tester.pumpWidget(const SizedBox.shrink());
    await session.dispose();
  });

  testWidgets('revealing a maintained overlay starts the texture', (
    tester,
  ) async {
    final updates = <Map<String, dynamic>>[];
    final session = await createPlaybackSession(tester, updates);
    final video = OverlayEntry(
      maintainState: true,
      builder: (_) => StreamSessionView(session),
    );
    final cover = OverlayEntry(
      opaque: true,
      builder: (_) => const SizedBox.expand(),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Overlay(initialEntries: [video, cover]),
      ),
    );
    await tester.pumpAndSettle();
    final box = tester.renderObject<RenderBox>(
      find.byType(StreamSessionViewTexture, skipOffstage: false),
    );
    expect(box.hasSize, isFalse);
    expect(updates, isEmpty);

    cover.remove();
    await tester.pumpAndSettle();
    final size = tester.getSize(find.byType(StreamSessionViewTexture));
    expect(updates.single, {
      'width': size.width,
      'height': size.height,
      'videoGravity': 'resizeAspect',
    });
    expect(tester.widget<Texture>(find.byType(Texture)).textureId, 7);

    video.remove();
    await tester.pumpWidget(const SizedBox.shrink());
    cover.dispose();
    video.dispose();
    await session.dispose();
  });

  testWidgets('a collapsed view starts the texture when expanded', (
    tester,
  ) async {
    final updates = <Map<String, dynamic>>[];
    final session = await createPlaybackSession(tester, updates);
    Widget preview(double width) => Center(
      child: SizedBox(
        width: width,
        height: 180,
        child: StreamSessionView(session),
      ),
    );

    await tester.pumpWidget(preview(0));
    await tester.pumpAndSettle();
    expect(updates, isEmpty);

    // Both native platforms truncate dimensions to integers.
    tester.binding.handleMetricsChanged();
    await tester.pumpWidget(preview(0.5));
    await tester.pumpAndSettle();
    expect(updates, isEmpty);

    await tester.pumpWidget(preview(320));
    await tester.pumpAndSettle();
    expect(updates.single, {
      'width': 320,
      'height': 180,
      'videoGravity': 'resizeAspect',
    });
    expect(tester.widget<Texture>(find.byType(Texture)).textureId, 7);
    await tester.pumpWidget(const SizedBox.shrink());
    await session.dispose();
  });

  testWidgets('texture updates stop when the view is removed', (tester) async {
    final updates = <Map<String, dynamic>>[];
    final gravities = updates.map((update) => update['videoGravity']);
    final session = await createPlaybackSession(tester, updates);
    await tester.pumpWidget(StreamSessionViewTexture(session));
    await tester.pumpAndSettle();
    expect(tester.widget<Texture>(find.byType(Texture)).textureId, 7);
    await tester.pumpWidget(
      StreamSessionViewTexture(session, videoGravity: VideoGravity.resize),
    );
    await tester.pumpAndSettle();
    expect(gravities, ['resizeAspect', 'resize']);

    tester.binding.handleMetricsChanged();
    await tester.pumpAndSettle();
    expect(gravities, ['resizeAspect', 'resize', 'resize']);

    tester.binding.handleMetricsChanged();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
    expect(updates, hasLength(3));
    await session.dispose();
  });

  for (final method in ['registerTexture', 'updateTexture']) {
    testWidgets('ignores a late $method reply after disposal', (tester) async {
      final reply = Completer<int>();
      var requested = false;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        MethodChannelHaishinKit.channel,
        (call) async {
          if (call.method == 'newSession') return 1;
          if (call.method == 'StreamSession#$method') {
            requested = true;
            return reply.future;
          }
          return null;
        },
      );
      final session = await StreamSession.create(
        'rtmp://example.com/live/test',
        StreamSessionMode.playback,
      );
      await tester.pumpWidget(StreamSessionViewTexture(session));
      expect(requested, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());

      reply.complete(7);
      await tester.pump();
      expect(tester.takeException(), isNull);
      await session.dispose();
    });
  }
}

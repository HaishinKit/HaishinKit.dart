import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:haishin_kit/src/desktop/native_library.dart';

import 'package:haishin_kit/src/screen_object/desktop_scene.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:haishin_kit/haishin_kit.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HaishinKitDesktop.registerWith();
  test(
    'bad video cannot replace the current scene, even when hidden',
    () async {
      final mixer = await MediaMixer.create();
      addTearDown(mixer.dispose);
      final screen = mixer.screen!;
      await screen.resize(const ScreenObjectSize(width: 320, height: 180));
      final label = TextScreenObject()..value = 'Live';
      screen.addChild(label);
      final bounds = await screen.getBounds();
      final valid = await screen.exportScene();
      final root = ScreenObjectContainer()
        ..size = const ScreenObjectSize(width: 640, height: 360);
      final group = ScreenObjectContainer();
      final clip = AssetScreenObject()
        ..elements = {'source': 'media/bad.mp4', 'looping': 'true'};
      group.addChild(clip);
      root.addChild(group);
      for (final hidden in [false, true]) {
        group.isVisible = !hidden;
        final archive = await convertScene(
          utf8.encode(
            jsonEncode({
              ...root.snapshot().toJson(),
              'resources': {
                'bad.mp4': {
                  'extension': '.mp4',
                  'bytes': base64Encode([1, 2, 3, 4]),
                },
              },
            }),
          ),
          read: false,
        );
        await expectLater(
          screen.importScene(archive),
          throwsA(isA<PlatformException>()),
        );
        expect(screen.children.single, same(label));
        expect(screen.size, const ScreenObjectSize(width: 320, height: 180));
        expect(await screen.getBounds(), bounds);
      }
      // A failed prepare must leave no stuck staging range on the next import.
      await screen.importScene(valid);
      expect(screen.children.last.id, label.id);
    },
  );

  test('empty media sources cannot be exported', () async {
    final mixer = await MediaMixer.create();
    addTearDown(mixer.dispose);
    final screen = mixer.screen!;
    for (final child in [ImageScreenObject(), AssetScreenObject()]) {
      screen.addChild(child);
      await expectLater(
        screen.exportScene(),
        throwsA(isA<PlatformException>()),
      );
      screen.removeChild(child);
    }
    expect(await screen.exportScene(), isNotEmpty);
  });
  test(
    'v1 mobile fixture imports media by name and replaces the default camera',
    () async {
      // Independently zipped single snapshot, version:1, no cornerRadius,
      // image source media/logo.png. Not produced by the desktop serializer.
      final fixture = base64Decode(
        'UEsDBBQAAAAIAAAAISiA+efpKwAAACkAAAANAAAAbWFuaWZlc3QuanNvbqtWSssvyk0sUbJSykjMLM7IzMvOLNErTk7NS1XSUSpLLSrOzM9TsjKsBQBQSwMEFAAAAAgAAAAhKMOlUg3GAAAAugEAAAoAAABzY2VuZS5qc29uzc/BasMwDAbgd/nPZgtd6EG3PcCuu4wenERzBLYVbKWjDXn34ZYxtr3AThJCv9C3wS4Lg1DHwpzhIBMISQeJDIcqVwZt+JDJZtDToXOYWcJsoEPf7Q5SX6XKEBlkZWWH6C+62osvQXKLRn43UOdgutxqucc7h0HNNIHanVmLXDWbj89RQk6c7ztnLibj7ylHbn0FbbvDOEucCmfQ2/YFkuRDE9w8UYP+1Rz7b8yx/w8WVF3L2N5PPIl/bH8/LDngJ/K0n/ZPUEsDBBQAAAAIAAAAISg5YQprQwAAAEYAAAAOAAAAbWVkaWEvbG9nby5wbmfrDPBz5+WS4mJgYOD19HAJYmBgYARhDjYGBgZ50SOdYAkXx5CKOck/zh/4IM/AysD4v3OmrSwDAwODp6ufyzqnhCYAUEsBAhQAFAAAAAgAAAAhKID55+krAAAAKQAAAA0AAAAAAAAAAAAAAAAAAAAAAG1hbmlmZXN0Lmpzb25QSwECFAAUAAAACAAAACEow6VSDcYAAAC6AQAACgAAAAAAAAAAAAAAAABWAAAAc2NlbmUuanNvblBLAQIUABQAAAAIAAAAISg5YQprQwAAAEYAAAAOAAAAAAAAAAAAAAAAAEQBAABtZWRpYS9sb2dvLnBuZ1BLBQYAAAAAAwADAK8AAACzAQAAAAA=',
      );
      final mixer = await MediaMixer.create();
      addTearDown(mixer.dispose);
      final screen = mixer.screen!;
      Future<Map<String, dynamic>> exported() async => jsonDecode(
        utf8.decode(await convertScene(await screen.exportScene(), read: true)),
      );
      final initial = await exported();
      expect(initial['children'].single['type'], 'video');
      expect(initial.containsKey('rights'), isFalse);
      await screen.importScene(fixture);
      expect(
        screen.children.single.elements['source'],
        startsWith('data:image/png;base64,'),
      );
      final imported = await exported();
      expect(imported['children'].single['id'], 'logo');
      expect(
        imported['children'].single['elements']['source'],
        'media/logo.png',
      );
      expect(imported['resources'].keys, ['logo.png']);
      final empty = {...imported, 'children': [], 'resources': {}};
      await screen.importScene(utf8.encode(jsonEncode(empty)));
      expect(screen.children, isEmpty);
      expect((await exported())['children'], isEmpty);
      await expectLater(
        screen.importScene(Uint8List(5)),
        throwsA(isA<PlatformException>()),
      );
      expect((await exported())['children'], isEmpty);
    },
  );

  test(
    'rejects oversized automatic raster dimensions before replacing a scene',
    () async {
      final mixer = await MediaMixer.create();
      addTearDown(mixer.dispose);
      final screen = mixer.screen!;
      final original = TextScreenObject()..value = 'Original';
      screen.addChild(original);
      final bounds = await screen.getBounds();
      final recorder = ui.PictureRecorder();
      ui.Canvas(
        recorder,
      ).drawColor(const ui.Color(0xffffffff), ui.BlendMode.src);
      final picture = recorder.endRecording();
      final image = await picture.toImage(1, 4096);
      picture.dispose();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      final source = Uri.dataFromBytes(
        Uint8List.sublistView(bytes!),
        mimeType: 'image/png',
      ).toString();
      final root = ScreenObjectContainer()
        ..size = const ScreenObjectSize(width: 320, height: 240);
      for (var i = 0; i < 2; i++) {
        root.addChild(
          ImageScreenObject()
            ..size = const ScreenObjectSize(width: 4095, height: 0)
            ..elements = {'source': source},
        );
      }
      final data = utf8.encode(jsonEncode(root.snapshot()));
      await expectLater(
        screen.importScene(data),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'reason',
            contains('raster budget'),
          ),
        ),
      );
      root.isVisible = false;
      root.children.last.isVisible = false;
      await expectLater(
        screen.importScene(utf8.encode(jsonEncode(root.snapshot()))),
        throwsFormatException,
      );
      expect(screen.children.single, same(original));
      expect(await screen.getBounds(), bounds);
      final saved = jsonDecode(
        utf8.decode(await convertScene(await screen.exportScene(), read: true)),
      );
      expect(saved['children'].first['type'], 'video');
    },
  );
  test('desktop scene archive restores IDs, text and embedded PNG', () async {
    final mixer = await MediaMixer.create();
    try {
      final screen = mixer.screen!;
      await screen.resize(const ScreenObjectSize(width: 640, height: 360));
      final title = TextScreenObject()..value = '字幕 🎥';
      final image = ImageScreenObject()
        ..setImage(
          ImageScreenObjectFormat.png,
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg==',
          ).buffer,
        );
      screen.addChild(title);
      screen.addChild(image);
      final archive = await screen.exportScene();
      expect(archive.take(2), [80, 75]);
      screen.removeChild(title);
      await screen.importScene(archive);
      expect(screen.children.first.type, 'video');
      expect(screen.children.first.elements['track'], '0');
      expect(screen.children.skip(1).map((c) => c.id), [title.id, image.id]);
      expect(screen.children[1].elements['value'], title.value);
      expect(screen.children.last.elements['source'], image.source);
      await expectLater(
        screen.importScene(Uint8List(3)),
        throwsA(isA<PlatformException>()),
      );
      expect(screen.children.length, 3);
    } finally {
      await mixer.dispose();
    }
  });

  test('nested layout, visibility and rights survive scene edits', () async {
    final mixer = await MediaMixer.create();
    try {
      final screen = mixer.screen!;
      await screen.resize(const ScreenObjectSize(width: 640, height: 360));
      final group = ScreenObjectContainer()
        ..size = const ScreenObjectSize(width: 320, height: 180)
        ..horizontalAlignment = HorizontalAlignment.right;
      final nested = ScreenObjectContainer()
        ..size = const ScreenObjectSize(width: 160, height: 90)
        ..verticalAlignment = VerticalAlignment.bottom;
      final label = TextScreenObject()
        ..size = const ScreenObjectSize(width: 120, height: 32)
        ..value = 'title';
      final video = VideoScreenObject()
        ..size = const ScreenObjectSize(width: 64, height: 32)
        ..horizontalAlignment = HorizontalAlignment.right;
      nested.addChild(label);
      nested.addChild(video);
      group.addChild(nested);
      screen.addChild(group);
      final positions = await screen.getBounds();
      expect(positions[label.id], const Rect.fromLTWH(320, 90, 120, 32));
      expect(positions[video.id], const Rect.fromLTWH(416, 90, 64, 32));
      group.isVisible = false;
      expect(await screen.getBounds(), isEmpty);
      group.isVisible = true;
      nested.removeChild(label);
      expect(
        (await screen.getBounds()).keys,
        unorderedEquals([group.id, nested.id, video.id]),
      );
      nested.addChild(label);
      final original = await screen.exportScene();
      final json = jsonDecode(
        utf8.decode(await convertScene(original, read: true)),
      );
      final rights = {
        'scene': {
          'title': '字幕',
          'creators': ['Author'],
          'credit': 'Attribution',
          'rightsHolders': ['Author'],
          'license': {'spdxId': 'CC0-1.0'},
        },
        'assets': [
          {
            'id': 'license-id',
            'credit': 'Photographer',
            'title': 'Artwork',
            'creators': ['Author'],
            'rightsHolders': ['Author'],
            'license': {'spdxId': 'CC0-1.0'},
            'permissions': <String, dynamic>{},
            'mediaPath': 'media/asset.png',
          },
        ],
      };
      json['children'].removeAt(0); // Scene deliberately excludes the camera.
      json['rights'] = rights;
      json['resources'] = {
        'asset.png': {
          'extension': '.png',
          'bytes': base64Encode([1, 2, 3]),
        },
      };
      final leaf = json['children'][0]['children'][0]['children'][0];
      leaf['type'] = 'vendorLayer';
      leaf['elements'] = {'payload': 'kept'};
      final archive = await convertScene(
        utf8.encode(jsonEncode(json)),
        read: false,
      );
      await screen.importScene(archive);
      expect(screen.children.length, 1);
      final restored = screen.children.single as ScreenObjectContainer;
      restored.horizontalAlignment = HorizontalAlignment.left;
      final updated = await screen.getBounds();
      expect(updated[video.id], const Rect.fromLTWH(96, 90, 64, 32));
      final encoded = await screen.exportScene();
      final result = jsonDecode(
        utf8.decode(await convertScene(encoded, read: true)),
      );
      expect(result['rights'], rights);
      expect(result['resources'], json['resources']);
      expect(result['id'], json['id']);
      final roundTripped = result['children'][0]['children'][0]['children'][0];
      expect(roundTripped['type'], 'vendorLayer');
      expect(roundTripped['elements'], {'payload': 'kept'});
      expect(result['children'].length, 1);
      expect(result['children'][0]['children'][0]['children'].length, 2);
      // A corrupt layout must not erase or partially replace the live graph.
      leaf['size']['width'] = -1;
      final corrupt = await convertScene(
        utf8.encode(jsonEncode(json)),
        read: false,
      );
      await expectLater(screen.importScene(corrupt), throwsFormatException);
      expect(await screen.getBounds(), updated);
      expect(screen.children.single, same(restored));
      leaf['id'] = group.id;
      await expectLater(
        convertScene(utf8.encode(jsonEncode(json)), read: false),
        throwsA(isA<PlatformException>()),
      );
      screen.removeChild(restored);
      expect(await screen.getBounds(), isEmpty);
    } finally {
      await mixer.dispose();
    }
  });
  test('parent positions children without cropping overflow', () async {
    final mixer = await MediaMixer.create();
    addTearDown(mixer.dispose);
    final session = await StreamSession.create(
      'rtmp://127.0.0.1/live/layout',
      StreamSessionMode.publish,
    );
    addTearDown(session.dispose);
    final screen = mixer.screen!;
    await screen.resize(const ScreenObjectSize(width: 160, height: 120));
    screen.addChild(await _greenBackground());
    final group = ScreenObjectContainer()
      ..size = const ScreenObjectSize(width: 32, height: 32)
      ..layoutMargin = const ScreenObjectEdgeInsets(
        left: 16,
        top: 16,
        right: 0,
        bottom: 0,
      );
    final image = ImageScreenObject()
      ..size = const ScreenObjectSize(width: 80, height: 40)
      ..setImage(
        ImageScreenObjectFormat.png,
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg==',
        ).buffer,
      );
    group.addChild(image);
    screen.addChild(group);
    final auto = ScreenObjectContainer()
      ..layoutMargin = const ScreenObjectEdgeInsets(
        left: 8,
        top: 4,
        right: 16,
        bottom: 12,
      );
    final centered = ScreenObjectContainer()
      ..size = const ScreenObjectSize(width: 40, height: 24)
      ..horizontalAlignment = HorizontalAlignment.center
      ..verticalAlignment = VerticalAlignment.middle
      ..layoutMargin = const ScreenObjectEdgeInsets(
        left: 14,
        top: 20,
        right: 0,
        bottom: 0,
      );
    auto.addChild(centered);
    screen.addChild(auto);
    final bounds = await screen.getBounds();
    expect(bounds[auto.id], const Rect.fromLTWH(8, 4, 136, 104));
    expect(bounds[centered.id], const Rect.fromLTWH(56, 44, 40, 24));
    await mixer.startRunning();
    await _awaitPixels(session, (green) => !green(72, 30) && green(112, 30));
    group.isVisible = false;
    await _awaitPixels(session, (green) => green(72, 30) && green(112, 30));
  });

  final clip = File('example/videos/SampleVideo_360x240_5mb.mp4');
  test(
    'video corner alpha masks a cropped asset and follows layout changes',
    () async {
      final mixer = await MediaMixer.create();
      addTearDown(mixer.dispose);
      final session = await StreamSession.create(
        'rtmp://127.0.0.1/live/corners',
        StreamSessionMode.publish,
      );
      addTearDown(session.dispose);
      final screen = mixer.screen!;
      await screen.resize(const ScreenObjectSize(width: 160, height: 120));
      screen.addChild(await _greenBackground());
      final asset = AssetScreenObject()
        ..source = clip.absolute.uri.toString()
        ..videoGravity = VideoGravity.resizeAspectFill
        ..size = const ScreenObjectSize(width: 96, height: 96)
        ..cornerRadius = 40;
      screen.addChild(asset);
      await mixer.startRunning();
      await _awaitPixels(
        session,
        (green) =>
            green(4, 4) && green(90, 90) && !green(48, 48) && green(100, 48),
      );
      asset.cornerRadius = 0;
      await _awaitPixels(
        session,
        (green) =>
            !green(4, 4) && !green(90, 90) && !green(48, 48) && green(100, 48),
      );
    },
    skip:
        !clip.existsSync() ||
        (!Platform.isWindows &&
            !const bool.fromEnvironment('HAISHINKIT_TEST_H264')),
  );
}

Future<ImageScreenObject> _greenBackground() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const ui.Color(0xff00ff00), ui.BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(160, 120);
  picture.dispose();
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return ImageScreenObject()
    ..setImage(ImageScreenObjectFormat.png, bytes!.buffer);
}

Future<void> _awaitPixels(
  StreamSession session,
  bool Function(bool Function(int, int)) matches,
) async {
  final read = DesktopNative.library
      .lookupFunction<
        Pointer<Uint8> Function(Int32, Pointer<Int32>, Pointer<Int32>),
        Pointer<Uint8> Function(int, Pointer<Int32>, Pointer<Int32>)
      >('hk_frame');
  final size = DesktopNative.allocate(8).cast<Int32>();
  try {
    for (var n = 0; n < 250; n++) {
      final frame = read(session.memory!, size, size + 1);
      if (frame != nullptr) {
        try {
          expect(size[0], 160);
          expect(size[1], 120);
          if (matches((x, y) {
            final offset = (y * size[0] + x) * 4;
            return frame[offset] < 40 &&
                frame[offset + 1] > 210 &&
                frame[offset + 2] < 40;
          })) {
            return;
          }
        } finally {
          DesktopNative.free(frame);
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    fail('Preview never reached the expected mask');
  } finally {
    DesktopNative.free(size.cast());
  }
}

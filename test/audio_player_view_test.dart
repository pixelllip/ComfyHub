// 画廊音频播放器的回归用例：
//   · 播放按钮的图标必须用 onPrimary（主题的全局 iconTheme 会盖掉
//     IconButton.filled 的默认前景色，图标和主色底几乎同色）；
//   · 必须有音量按钮与音量滑块，静音后可以恢复原音量；
//   · 播放器销毁时会停止播放。
// ignore_for_file: depend_on_referenced_packages
import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:viewer/core/theme.dart';
import 'package:viewer/widgets/audio_player_view.dart';

void main() {
  late _FakeAudioplayersPlatform fakePlatform;
  late AudioplayersPlatformInterface oldPlatform;
  late GlobalAudioplayersPlatformInterface oldGlobal;

  setUp(() {
    oldPlatform = AudioplayersPlatformInterface.instance;
    oldGlobal = GlobalAudioplayersPlatformInterface.instance;
    fakePlatform = _FakeAudioplayersPlatform();
    AudioplayersPlatformInterface.instance = fakePlatform;
    GlobalAudioplayersPlatformInterface.instance = _FakeGlobalPlatform();
  });

  tearDown(() {
    AudioplayersPlatformInterface.instance = oldPlatform;
    GlobalAudioplayersPlatformInterface.instance = oldGlobal;
  });

  testWidgets('播放图标用 onPrimary，音量按钮可静音并恢复原音量', (tester) async {
    final theme = AppTheme.build(Brightness.dark);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: const Scaffold(
          body: AudioPlayerView(url: 'http://127.0.0.1/a.mp3', title: 'a.mp3'),
        ),
      ),
    );
    await tester.pump();

    final playIcon = tester.widget<Icon>(find.byIcon(Icons.play_arrow));
    expect(playIcon.color, theme.colorScheme.onPrimary);

    expect(find.byTooltip('静音'), findsOneWidget);
    expect(find.byType(Slider), findsNWidgets(2));

    // 音量控件和播放进度同一行，只占右侧一小块，不再另起一整行。
    final progressRect = tester.getRect(find.byType(Slider).first);
    final volumeRect = tester.getRect(find.byType(Slider).last);
    final muteRect = tester.getRect(find.byTooltip('静音'));
    expect(
      (volumeRect.center.dy - progressRect.center.dy).abs(),
      lessThan(2),
      reason: '音量滑块要和进度条同一行',
    );
    expect(
      (muteRect.center.dy - progressRect.center.dy).abs(),
      lessThan(2),
      reason: '静音按钮也要在同一行',
    );
    expect(volumeRect.width, lessThanOrEqualTo(68.5));
    expect(volumeRect.left, greaterThanOrEqualTo(muteRect.right - 0.5));
    expect(
      muteRect.left,
      greaterThanOrEqualTo(progressRect.right - 0.5),
      reason: '音量区排在进度条右边',
    );

    final volumeSlider = tester.widget<Slider>(find.byType(Slider).last);
    volumeSlider.onChanged!(0.3);
    await tester.pump();
    expect(fakePlatform.volumes.last, closeTo(0.3, 0.001));

    await tester.tap(find.byTooltip('静音'));
    await tester.pump();
    expect(find.byIcon(Icons.volume_off), findsOneWidget);
    expect(fakePlatform.volumes.last, 0);

    await tester.tap(find.byTooltip('取消静音'));
    await tester.pump();
    expect(find.byIcon(Icons.volume_down), findsOneWidget);
    expect(fakePlatform.volumes.last, closeTo(0.3, 0.001));

    await tester.pumpWidget(const SizedBox());
    expect(fakePlatform.stopped, isNotEmpty);
  });

  testWidgets('360 / 320 窄屏：音量与进度条仍在一行，不溢出', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1.0;
    for (final width in const [360.0, 320.0]) {
      tester.view.physicalSize = Size(width, 640);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.build(Brightness.dark),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                child: const AudioPlayerView(
                  url: 'http://127.0.0.1/a.mp3',
                  title: 'a.mp3',
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull, reason: '$width 宽不许 overflow');
      expect(find.byType(Slider), findsNWidgets(2));
      final progress = tester.getRect(find.byType(Slider).first);
      final volume = tester.getRect(find.byType(Slider).last);
      final mute = tester.getRect(find.byTooltip('静音'));
      expect(
        (volume.center.dy - progress.center.dy).abs(),
        lessThan(2),
        reason: '$width 宽下音量仍在进度条同一行',
      );
      expect(volume.right, lessThanOrEqualTo(width));
      expect(progress.width, greaterThan(40), reason: '进度条仍要保留可拖动宽度');
      expect(mute.right, lessThanOrEqualTo(volume.left + 0.5));
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }
  });
}

class _FakeAudioplayersPlatform extends AudioplayersPlatformInterface {
  final List<double> volumes = [];
  final List<String> stopped = [];
  final List<String> released = [];

  @override
  Future<void> create(String playerId) async {}

  @override
  Stream<AudioEvent> getEventStream(String playerId) => const Stream.empty();

  @override
  Future<void> setVolume(String playerId, double volume) async {
    volumes.add(volume);
  }

  @override
  Future<void> stop(String playerId) async {
    stopped.add(playerId);
  }

  @override
  Future<void> release(String playerId) async {
    released.add(playerId);
  }

  @override
  Future<void> dispose(String playerId) async {}

  @override
  Future<int?> getCurrentPosition(String playerId) async => null;

  @override
  Future<int?> getDuration(String playerId) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeGlobalPlatform extends GlobalAudioplayersPlatformInterface {
  @override
  Future<void> init() async {}

  @override
  Stream<GlobalAudioEvent> getGlobalEventStream() => const Stream.empty();

  @override
  Future<void> setGlobalAudioContext(AudioContext ctx) async {}

  @override
  Future<void> emitGlobalLog(String message) async {}

  @override
  Future<void> emitGlobalError(String code, String message) async {}
}

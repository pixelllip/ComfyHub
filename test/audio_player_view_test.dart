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

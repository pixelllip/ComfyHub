import 'dart:io' show File;

import 'package:audioplayers/audioplayers.dart';
import 'package:material_ui/material_ui.dart';

import '../core/theme.dart';

/// 音频播放器（audioplayers，Windows / Android / iOS 都支持）。
class AudioPlayerView extends StatefulWidget {
  final String url;

  /// 本机缓存原件；有它就不走网络（手机离线 / 远程访问都靠它）。
  final File? file;
  final String title;

  const AudioPlayerView({
    super.key,
    required this.url,
    this.file,
    this.title = '',
  });

  @override
  State<AudioPlayerView> createState() => _AudioPlayerViewState();
}

class _AudioPlayerViewState extends State<AudioPlayerView> {
  final _player = AudioPlayer();
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _playing = false;
  String? _error;
  bool _dragging = false;
  double _dragValue = 0;
  double _volume = 1;
  double _restoreVolume = 1;

  @override
  void initState() {
    super.initState();
    _player.onPositionChanged.listen((p) {
      if (!_dragging && mounted) setState(() => _position = p);
    });
    _player.onDurationChanged.listen((d) {
      if (mounted) setState(() => _duration = d);
    });
    _player.onPlayerStateChanged.listen((s) {
      if (mounted) setState(() => _playing = s == PlayerState.playing);
    });
    _player.onPlayerComplete.listen((_) {
      if (mounted) {
        setState(() {
          _playing = false;
          _position = Duration.zero;
        });
      }
    });
  }

  @override
  void dispose() {
    // dispose 会先停止并释放音源：关掉播放器所在的窗口 / 页面时，音频不能继续播。
    _player.dispose();
    super.dispose();
  }

  Future<void> _toggle() async {
    try {
      if (_playing) {
        await _player.pause();
      } else if (_position > Duration.zero && _position < _duration) {
        await _player.resume();
      } else {
        await _player.setVolume(_volume);
        await _player.play(
          widget.file != null
              ? DeviceFileSource(widget.file!.path)
              : UrlSource(widget.url),
        );
      }
    } catch (e) {
      setState(() => _error = '$e');
    }
  }

  bool get _muted => _volume <= 0;

  Future<void> _setVolume(double value) async {
    final volume = value.clamp(0.0, 1.0);
    if (volume > 0) _restoreVolume = volume;
    setState(() => _volume = volume);
    try {
      await _player.setVolume(volume);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text('音量调节失败：$e')));
    }
  }

  Future<void> _toggleMute() =>
      _setVolume(_muted ? (_restoreVolume > 0 ? _restoreVolume : 1) : 0);

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final total = _duration.inMilliseconds;
    final value = _dragging
        ? _dragValue
        : _position.inMilliseconds.clamp(0, total == 0 ? 1 : total).toDouble();

    return Container(
      // 紧凑布局：以前是"64px 大图标 + 居中标题 + 播放行"三行，光组件本身就 ~230px，
      // 详情页一打开音频就吃掉大半屏。现在压成"小图标 + 标题一行 + 播放行一行"。
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 10),
      // 播放器是"浮在页面上的一块"，走 raised 角色（深色 High、浅色白 + 描边）：
      // 以前是 `primary → tertiary` 的半透明渐变，叠在页面上既没有边界，
      // 也不属于任何一档角色（`ui-conventions.md` §10）。
      decoration: AppSurfaces.raisedBox(
        theme,
        borderRadius: AppShapes.of(context).largeRadius,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.title.isNotEmpty) ...[
            Row(
              children: [
                Icon(
                  Icons.graphic_eq,
                  size: 26,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
          ],
          if (_error != null)
            Text(
              '播放失败: $_error',
              style: TextStyle(color: theme.colorScheme.error),
              textAlign: TextAlign.center,
            )
          else
            LayoutBuilder(
              builder: (context, constraints) {
                // 音量只占播放进度行右侧一小块；窄屏再收一档，让进度条仍有
                // 可拖动的宽度，不折到第二行。
                final compact = constraints.maxWidth < 400;
                final volumeWidth = compact ? 52.0 : 68.0;
                final muteWidth = compact ? 26.0 : 32.0;
                final timeStyle = compact
                    ? theme.textTheme.labelSmall?.copyWith(fontSize: 10)
                    : theme.textTheme.labelMedium;
                return Row(
                  children: [
                    IconButton.filled(
                      iconSize: 24,
                      visualDensity: VisualDensity.compact,
                      tooltip: _playing ? '暂停' : '播放',
                      onPressed: _toggle,
                      // 主题的全局 iconTheme 会覆盖 IconButton.filled 的前景色，
                      // 导致图标颜色与主色底几乎一样、看不清；这里显式指定 onPrimary。
                      style: IconButton.styleFrom(
                        backgroundColor: colors.primary,
                        foregroundColor: colors.onPrimary,
                      ),
                      icon: Icon(
                        _playing ? Icons.pause : Icons.play_arrow,
                        color: colors.onPrimary,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Text(_fmt(_position), style: timeStyle),
                    Expanded(
                      child: Slider(
                        value: value,
                        max: (total == 0 ? 1 : total).toDouble(),
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        onChanged: total == 0
                            ? null
                            : (v) => setState(() {
                                _dragging = true;
                                _dragValue = v;
                              }),
                        onChangeEnd: total == 0
                            ? null
                            : (v) async {
                                await _player.seek(
                                  Duration(milliseconds: v.toInt()),
                                );
                                setState(() {
                                  _dragging = false;
                                  _position = Duration(
                                    milliseconds: v.toInt(),
                                  );
                                });
                              },
                      ),
                    ),
                    Text(_fmt(_duration), style: timeStyle),
                    const SizedBox(width: 2),
                    IconButton(
                      iconSize: 20,
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: BoxConstraints.tightFor(
                        width: muteWidth,
                        height: 40,
                      ),
                      tooltip: _muted ? '取消静音' : '静音',
                      onPressed: _toggleMute,
                      icon: Icon(
                        _muted
                            ? Icons.volume_off
                            : (_volume < 0.5
                                  ? Icons.volume_down
                                  : Icons.volume_up),
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                    SizedBox(
                      width: volumeWidth,
                      child: Slider(
                        value: _volume,
                        min: 0,
                        max: 1,
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        onChanged: _setVolume,
                      ),
                    ),
                  ],
                );
              },
            ),
        ],
      ),
    );
  }
}

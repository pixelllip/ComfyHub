import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// 消息气泡渲染结果的版本号。
///
/// 气泡的上下 padding、Markdown 间距、折叠块的默认高度等只要动了，旧高度就不再
/// 可信；改这些代码时把版本号加一，本地缓存会自然整体失配并重新测量。
const int kMessageExtentRenderVersion = 3;

/// 一条消息的高度缓存键。
///
/// 宽度、文字缩放、排版特征与渲染版本**都必须进键**：同一条消息在不同窗口宽度、
/// 字号和主题下高度不同；只按消息 id 存会把错误高度带到另一台设备或另一次缩放。
/// 宽度按逻辑像素取整，避免拖动分栏时每 0.1px 生成一个永不命中的桶。
String messageExtentLayoutKey({
  required double width,
  required double textScale,
  required String typography,
}) =>
    'w${width.round()}|ts${textScale.toStringAsFixed(3)}|'
    'ty$typography|rv$kMessageExtentRenderVersion';

/// AI 会话消息的**本地高度缓存**。
///
/// 它只是布局估算，不是会话内容：
///   * 每条记录 = 消息 id 在某个布局条件下量出来的外部高度（含条目自身上下 padding）；
///   * 键里带内容签名，消息正文 / 块发生变化后旧值自动失配；
///   * 按设备落盘到应用支持目录（Windows 便携版落在 `app-support`），**不**写会话库、
///     不进跨设备同步载荷；文件丢了、坏了，只是下一次从估算重新收敛；
///   * 有容量上限，超出后按最近使用的布局桶淘汰。
class AiMessageExtentCache {
  AiMessageExtentCache();

  /// 全局生产实例。页面也可以在构造时注入别的实例（测试用）。
  static final AiMessageExtentCache instance = AiMessageExtentCache();

  static const int _fileVersion = 1;
  static const int _maxBuckets = 8;
  static const int _maxEntries = 20000;
  static const String _fileName = 'ai-message-extents.json';

  /// 布局键 →（消息 id → 高度 + 内容签名）。
  ///
  /// 外层 Map 的插入顺序就是“最近使用顺序”：写入时把桶移到末尾，淘汰时从最旧开始。
  final Map<String, Map<String, _MessageExtentEntry>> _buckets = {};
  int _entryCount = 0;

  File? _file;
  bool _initialized = false;
  Timer? _saveTimer;
  Future<void> _saveQueue = Future<void>.value();

  /// 最近一次落盘失败的原因（成功时清空）。
  ///
  /// 高度缓存失败只影响滚动条精度、不影响内容，所以不拦任何操作；但也不假装成功。
  String? lastWriteError;

  bool get isPersistent => _file != null;

  /// 读一次本机缓存。必须在首帧之前调用才会命中（[main] 里已调用）。
  ///
  /// 未调用 / 调用失败时保持纯内存缓存，界面照常工作。
  Future<void> init({Directory? root}) async {
    if (_initialized) return;
    _initialized = true;
    try {
      final dir = root ?? await getApplicationSupportDirectory();
      if (!await dir.exists()) await dir.create(recursive: true);
      final file = File('${dir.path}${Platform.pathSeparator}$_fileName');
      _file = file;
      if (await file.exists()) await _load(file);
    } catch (e) {
      lastWriteError = '$e';
      debugPrint('[ai-extents] 初始化本地高度缓存失败（只影响滚动条精度）：$e');
    }
  }

  /// 取一个仍然有效的高度；内容签名或布局条件不匹配时返回 null。
  double? lookup({
    required String layoutKey,
    required String messageId,
    required String signature,
  }) {
    final entry = _buckets[layoutKey]?[messageId];
    if (entry == null || entry.signature != signature) return null;
    return entry.height;
  }

  /// 写入一条实测高度。
  void put({
    required String layoutKey,
    required String messageId,
    required String signature,
    required double height,
  }) {
    if (!height.isFinite || height <= 0) return;
    final bucket = _buckets.remove(layoutKey) ?? <String, _MessageExtentEntry>{};
    if (!bucket.containsKey(messageId)) _entryCount++;
    bucket[messageId] = _MessageExtentEntry(height, signature);
    _buckets[layoutKey] = bucket;
    _trim();
    _scheduleSave();
  }

  /// 清空所有布局桶（下次访问从空缓存开始）。
  void clear() {
    _buckets.clear();
    _entryCount = 0;
    _scheduleSave();
  }

  /// 立即落盘（合并并发调用；没有持久化文件时是空操作）。
  Future<void> flush() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    final file = _file;
    if (file == null) return;
    final payload = jsonEncode(<String, Object?>{
      'version': _fileVersion,
      'renderVersion': kMessageExtentRenderVersion,
      'buckets': <String, Object?>{
        for (final bucket in _buckets.entries)
          bucket.key: <String, Object?>{
            for (final entry in bucket.value.entries)
              entry.key: <Object?>[entry.value.height, entry.value.signature],
          },
      },
    });
    _saveQueue = _saveQueue.then((_) async {
      try {
        final part = File('${file.path}.part');
        await part.writeAsString(payload, flush: true);
        if (await file.exists()) await file.delete();
        await part.rename(file.path);
        lastWriteError = null;
      } catch (e) {
        lastWriteError = '$e';
        debugPrint('[ai-extents] 写入本地高度缓存失败（只影响下次启动的命中率）：$e');
      }
    });
    await _saveQueue;
  }

  Future<void> _load(File file) async {
    try {
      final text = await file.readAsString();
      if (text.trim().isEmpty) return;
      final raw = jsonDecode(text);
      if (raw is! Map || raw['version'] != _fileVersion) return;
      final buckets = raw['buckets'];
      if (buckets is! Map) return;
      for (final bucketEntry in buckets.entries) {
        final key = bucketEntry.key;
        final rawBucket = bucketEntry.value;
        if (key is! String || rawBucket is! Map) continue;
        final bucket = <String, _MessageExtentEntry>{};
        for (final rawEntry in rawBucket.entries) {
          final id = rawEntry.key;
          final value = rawEntry.value;
          if (id is! String || value is! List || value.length < 2) continue;
          final height = value[0];
          final signature = value[1];
          if (height is! num ||
              !height.isFinite ||
              height <= 0 ||
              signature is! String) {
            continue;
          }
          bucket[id] = _MessageExtentEntry(height.toDouble(), signature);
        }
        if (bucket.isNotEmpty) {
          _buckets[key] = bucket;
          _entryCount += bucket.length;
        }
      }
      _trim();
    } catch (e) {
      // 缓存文件坏了就按空缓存处理，绝不拦住启动。
      debugPrint('[ai-extents] 读取本地高度缓存失败，按空缓存继续：$e');
    }
  }

  void _scheduleSave() {
    if (_file == null) return;
    _saveTimer?.cancel();
    // 流式回包 / 拖动分栏会连续量出高度：每次变化都把定时器往后推，等安静一秒再
    // 整份落盘。否则长会话的缓存文件会被一个字一个地重写。
    _saveTimer = Timer(const Duration(seconds: 1), () {
      _saveTimer = null;
      unawaited(flush());
    });
  }

  void _trim() {
    if (_buckets.length <= _maxBuckets && _entryCount <= _maxEntries) return;
    while (_buckets.length > _maxBuckets) {
      final removed = _buckets.remove(_buckets.keys.first);
      _entryCount -= removed?.length ?? 0;
    }
    var excess = _entryCount - _maxEntries;
    if (excess <= 0) return;
    for (final key in _buckets.keys.toList(growable: false)) {
      final bucket = _buckets[key]!;
      while (excess > 0 && bucket.isNotEmpty) {
        bucket.remove(bucket.keys.first);
        excess--;
        _entryCount--;
      }
      if (bucket.isEmpty) _buckets.remove(key);
      if (excess <= 0) break;
    }
  }
}

class _MessageExtentEntry {
  const _MessageExtentEntry(this.height, this.signature);

  final double height;
  final String signature;
}

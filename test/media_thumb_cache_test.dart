// 缩略图的"磁盘缓存是否能在第一帧直接用上"回归。
//
// 手机端会把看过的缩略图落到本机。以前第一帧永远先画网络图，异步查到磁盘
// 文件后再换成 `Image.file` —— 中途换 provider 会让这一格先空白一帧，
// 换页 / 重进画廊时看起来就是"每张图闪一下"。
//
// `cachedSync` 就是给第一帧用的同步入口：只查内存索引（不碰磁盘），
// 命中时 `CachedThumbImage` 第一帧就是 `FileImage`，不经过网络。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:viewer/core/api_client.dart';
import 'package:viewer/core/media_cache.dart';

ApiClient _api() => ApiClient(
  'http://desk.test',
  client: MockClient((request) async => http.Response.bytes([1, 2, 3], 200)),
);

void main() {
  late Directory root;

  setUp(() async {
    root = Directory(
      '${Directory.current.path}/build/.scratch/media-thumb-${DateTime.now().microsecondsSinceEpoch}',
    );
    await root.create(recursive: true);
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('cachedSync 只认已经落盘、且索引里记过的那一条', () async {
    final cache = MediaCache(root: root, enabled: true);

    expect(cache.cachedSync(7, thumb: true), isNull, reason: '还没缓存过');

    await cache.ensure(7, url: '/api/media/7/thumb', thumb: true, api: _api());
    expect(cache.cachedSync(7, thumb: true), isNotNull);
    expect(cache.cachedSync(7, thumb: false), isNull, reason: '缩略图与原件分开');
    expect(cache.cachedSync(8, thumb: true), isNull);
  });

  test('桌面（缓存关闭）时不做同步查询', () async {
    final cache = MediaCache(root: root, enabled: false);
    await cache.ensure(7, url: '/api/media/7/thumb', thumb: true, api: _api());
    expect(cache.cachedSync(7, thumb: true), isNull);
  });
}

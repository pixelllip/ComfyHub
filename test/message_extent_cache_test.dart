import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:viewer/core/message_extent_cache.dart';

void main() {
  test('按布局键和内容签名命中；签名或布局条件不符时不命中', () async {
    final dir = await Directory.systemTemp.createTemp('comfyhub-extents-');
    addTearDown(() => dir.delete(recursive: true));
    final cache = AiMessageExtentCache();
    await cache.init(root: dir);

    cache.put(
      layoutKey: 'w400|ts1.0',
      messageId: 'm1',
      signature: '正文长度 10',
      height: 128.5,
    );
    expect(
      cache.lookup(layoutKey: 'w400|ts1.0', messageId: 'm1', signature: '正文长度 10'),
      128.5,
    );
    expect(
      cache.lookup(layoutKey: 'w400|ts1.0', messageId: 'm1', signature: '正文长度 11'),
      isNull,
      reason: '消息内容变了，旧高度不能再用',
    );
    expect(
      cache.lookup(layoutKey: 'w401|ts1.0', messageId: 'm1', signature: '正文长度 10'),
      isNull,
      reason: '宽度变了，旧高度不能再用',
    );
    await cache.flush();

    final reloaded = AiMessageExtentCache();
    await reloaded.init(root: dir);
    expect(
      reloaded.lookup(
        layoutKey: 'w400|ts1.0',
        messageId: 'm1',
        signature: '正文长度 10',
      ),
      128.5,
      reason: '本机重启后应能命中上次量过的高度',
    );
  });

  test('clear 同时清掉内存与落盘记录', () async {
    final dir = await Directory.systemTemp.createTemp('comfyhub-extents-');
    addTearDown(() => dir.delete(recursive: true));
    final cache = AiMessageExtentCache();
    await cache.init(root: dir);
    cache.put(
      layoutKey: 'w400',
      messageId: 'm1',
      signature: 's1',
      height: 80,
    );
    await cache.flush();
    cache.clear();
    await cache.flush();

    final reloaded = AiMessageExtentCache();
    await reloaded.init(root: dir);
    expect(
      reloaded.lookup(layoutKey: 'w400', messageId: 'm1', signature: 's1'),
      isNull,
    );
  });
}

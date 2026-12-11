import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:viewer/core/api_client.dart';
import 'package:viewer/core/settings_store.dart';
import 'package:viewer/pages/gallery_page.dart';
import 'package:viewer/state/library_store.dart';
import 'package:viewer/widgets/media_thumb.dart';
import 'package:viewer/widgets/paged_swipe.dart';

MockClient _client({int total = 60}) {
  return MockClient((request) async {
    final path = request.url.path;
    final page = int.tryParse(request.url.queryParameters['page'] ?? '1') ?? 1;
    final size =
        int.tryParse(request.url.queryParameters['size'] ?? '24') ?? 24;
    Object? body;
    var status = 200;
    if (path == '/api/media') {
      final start = (page - 1) * size;
      final end = (start + size).clamp(0, total);
      body = {
        'items': [
          for (var i = start; i < end; i++)
            {
              'id': i + 1,
              'kind': 'IMAGE',
              'title': 'shot-${i + 1}.png',
              'originalName': 'shot-${i + 1}.png',
              'storedName': 's${i + 1}.png',
              'mimeType': 'image/png',
              'sizeBytes': 1024,
              'favorite': false,
              'source': 'ComfyUI',
              'createdAt': '2026-11-07T01:00:00.000Z',
              'fileUrl': '/api/media/${i + 1}/file',
              'thumbUrl': '/api/media/${i + 1}/thumb',
            },
        ],
        'total': total,
        'page': page,
        'size': size,
        'pages': (total + size - 1) ~/ size,
      };
    } else if (path == '/api/tags' || path == '/api/tags/categories') {
      body = <Object>[];
    } else if (path == '/api/stats') {
      body = {
        'prompts': 0,
        'media': total,
        'tags': 0,
        'favoritePrompts': 0,
        'favoriteMedia': 0,
        'byKind': <String, int>{},
        'byMediaKind': <String, int>{},
      };
    } else if (path == '/api/prompts') {
      body = {
        'items': <Object>[],
        'total': 0,
        'page': 1,
        'size': 24,
        'pages': 0,
      };
    } else {
      status = 404;
      body = {'error': 'not found: $path'};
    }
    return http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  });
}

Future<LibraryStore> _store() async {
  SharedPreferences.setMockInitialValues({});
  final settings = SettingsStore();
  await settings.load();
  final store = LibraryStore(
    settings,
    api: ApiClient(settings.baseUrl, client: _client()),
  );
  await store.refreshAll();
  return store;
}

void main() {
  testWidgets('measure gallery layout', (tester) async {
    tester.view.physicalSize = const Size(1440, 920);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final store = await _store();
    addTearDown(store.dispose);
    store.updateViewport(const Size(1440, 920));
    await store.refreshAll();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibraryStore>.value(value: store),
          ChangeNotifierProvider<SettingsStore>.value(value: store.settings),
        ],
        child: const MaterialApp(home: GalleryPage()),
      ),
    );
    await tester.pumpAndSettle();

    Rect? rectOf(Finder f) {
      if (f.evaluate().isEmpty) return null;
      return tester.getRect(f.first);
    }

    final grid = rectOf(find.byType(GridView));
    final bar = rectOf(find.byType(PageBar));
    final thumbs = find.byType(MediaThumb);
    final cells = <Rect>[
      for (var i = 0; i < thumbs.evaluate().length; i++)
        tester.getRect(thumbs.at(i)),
    ];
    final visible = cells
        .where((r) => r.top >= 0 && r.bottom <= 920)
        .toList();
    // ignore: avoid_print
    print('pageSize=${store.pageSize} pages=${store.media.pages} '
        'items=${store.media.items.length} thumbs=${cells.length} '
        'grid=$grid bar=$bar visible=${visible.length}');
    // ignore: avoid_print
    print('first cells: ${cells.take(8).toList()}');
    // ignore: avoid_print
    print('last cells: ${cells.length > 4 ? cells.sublist(cells.length - 4) : cells}');
    // ignore: avoid_print
    print('toolbar band=${rectOf(find.byType(Material).first)}');
  });
}

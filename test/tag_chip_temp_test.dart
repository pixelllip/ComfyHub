import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:viewer/widgets/common.dart';

void main() {
  testWidgets('TEMP TagChip 长标签在窄容器里截成省略号', (tester) async {
    const tag = '这是一个非常非常长而且还会继续变长的标签名字用来验证省略号是否生效并且继续加长';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(width: 200, child: TagChip(label: tag)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final p = tester.renderObject<RenderParagraph>(find.text(tag));
    // ignore: avoid_print
    print('didExceed=${p.didExceedMaxLines} width=${p.size.width} chip=${tester.getSize(find.byType(TagChip))}');
    expect(p.didExceedMaxLines, isTrue);
    expect(tester.getSize(find.byType(TagChip)).width, lessThanOrEqualTo(200));
    expect(tester.getSize(find.text(tag)).width, lessThan(200));
  });

  testWidgets('TEMP Wrap 里的长标签同样截断', (tester) async {
    const tag = '这是一个非常非常长而且还会继续变长的标签名字用来验证省略号是否生效并且继续加长';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 400,
              child: Wrap(children: [TagChip(label: tag)]),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final p = tester.renderObject<RenderParagraph>(find.text(tag));
    // ignore: avoid_print
    print('wrap didExceed=${p.didExceedMaxLines} width=${p.size.width} chip=${tester.getSize(find.byType(TagChip))}');
    expect(p.didExceedMaxLines, isTrue);
    expect(tester.takeException(), isNull);
  });
}

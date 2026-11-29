import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:viewer/models/models.dart';
import 'package:viewer/widgets/workflow_blueprint_page.dart';
import 'package:viewer/widgets/workflow_picker.dart';
import 'test_helpers.dart';

/// 「选择现有工作流」对话框：修改日期 / 来源 / 蓝图入口 / 只读锁。
///
/// 只喂假数据，不碰网络。
void main() {
  disableDetailWindowsForTest();
  ComfyWorkflowFile file({int galleryMediaCount = 2}) => ComfyWorkflowFile(
    name: 'moss t2i.json',
    path: r'D:\comfy\workflows\moss t2i.json',
    bytes: 2048,
    modifiedAt: '2026-11-18T12:30:00Z',
    sourceDir: r'D:\ComfyUI\user\default\workflows',
    format: 'ui',
    inLibrary: true,
    galleryMediaCount: galleryMediaCount,
  );

  Future<ComfyWorkflowFile?> open(
    BuildContext context, {
    int galleryMediaCount = 2,
    Future<String> Function(String path)? readRaw,
    BlueprintDiagnose? diagnose,
  }) {
    return showWorkflowPicker(
      context,
      loadList: ({String? q}) async => ComfyWorkflowList(
        files: [file(galleryMediaCount: galleryMediaCount)],
        total: 1,
      ),
      readRaw: readRaw,
      diagnose: diagnose,
    );
  }

  Map<String, dynamic> blueprintJson() => {
    'format': 'ui',
    'objectInfo': false,
    'counts': {'nodes': 0, 'edges': 0, 'groups': 0, 'errors': 0, 'warnings': 0},
    'nodes': <Object>[],
    'edges': <Object>[],
    'groups': <Object>[],
    'issues': <Object>[],
    'warnings': <Object>[],
  };

  Future<void> pumpPicker(
    WidgetTester tester, {
    required Future<void> Function(BuildContext context) onPressed,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => onPressed(context),
                child: const Text('打开选择器'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开选择器'));
    await tester.pumpAndSettle();
  }

  testWidgets('列出本机工作流：修改日期 / 获取来源 / 只读锁都写明', (tester) async {
    await pumpPicker(tester, onPressed: (context) => open(context));

    expect(find.text('moss t2i.json'), findsOneWidget);
    // 修改日期（本地时区显示）与来源必须都在
    expect(find.textContaining('修改于 2026-11-18'), findsOneWidget);
    expect(find.textContaining('本机 ComfyUI 保存'), findsOneWidget);
    expect(find.textContaining(r'user\default\workflows'), findsOneWidget);
    // 绑定过画廊产物 → 只读；格式也在
    expect(find.textContaining('界面格式'), findsOneWidget);
    expect(find.textContaining('已绑定 2 张画廊产物'), findsOneWidget);
    expect(find.textContaining('只读'), findsWidgets);
  });

  testWidgets('点一行 = 选中并返回路径（写回输入框用）', (tester) async {
    ComfyWorkflowFile? picked;
    await pumpPicker(
      tester,
      onPressed: (context) async {
        picked = await open(context);
      },
    );

    await tester.tap(find.text('moss t2i.json'));
    await tester.pumpAndSettle();
    expect(picked?.path, r'D:\comfy\workflows\moss t2i.json');
  });

  testWidgets('行尾「预览蓝图」能进详情；绑定画廊产物时是只读，不给保存', (tester) async {
    await pumpPicker(
      tester,
      onPressed: (context) => open(
        context,
        readRaw: (path) async => '{"nodes":[],"links":[]}',
        diagnose: (raw, {bool diagnose = true}) async => blueprintJson(),
      ),
    );

    final preview = find.byKey(
      const ValueKey(r'workflow-blueprint-D:\comfy\workflows\moss t2i.json'),
    );
    expect(preview, findsOneWidget, reason: '有取数入口时才显示蓝图按钮');
    await tester.tap(preview);
    await tester.pumpAndSettle();

    expect(find.byType(WorkflowBlueprintPage), findsOneWidget);
    expect(
      find.byKey(const Key('blueprint-read-only')),
      findsOneWidget,
      reason: '绑定画廊产物的工作流必须挂只读锁',
    );
    // 只读时不给保存按钮（保存入口不是"点了才报错"）
    expect(find.byIcon(Icons.save_alt_outlined), findsNothing);
  });

  testWidgets('未绑定画廊产物的那份：蓝图按钮提示可改参数，不挂只读锁', (tester) async {
    await pumpPicker(
      tester,
      onPressed: (context) => open(
        context,
        galleryMediaCount: 0,
        readRaw: (path) async => '{"nodes":[],"links":[]}',
        diagnose: (raw, {bool diagnose = true}) async => blueprintJson(),
      ),
    );

    expect(find.textContaining('未绑定画廊产物'), findsOneWidget);
    expect(find.textContaining('可改参数'), findsWidgets);
    await tester.tap(
      find.byKey(
        const ValueKey(r'workflow-blueprint-D:\comfy\workflows\moss t2i.json'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('blueprint-read-only')), findsNothing);
  });
}

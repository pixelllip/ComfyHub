import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import '../lib/core/theme.dart';
import '../lib/models/ai_models.dart';
import '../lib/pages/ai_skill_bundles.dart';
import '../lib/state/ai_workspace_store.dart';

/// 一个**只填了组合数据**的 store：编辑器与预览都只读 `skillBundles` 与勾选状态，
/// 不打任何接口（`AiWorkspaceStore` 的接口调用都在方法里，构造时不发起）。
AiWorkspaceStore _storeWith(List<AiSkillBundle> bundles) {
  final store = AiWorkspaceStore();
  store.skillBundles = bundles;
  return store;
}

/// 与后端出厂定义同形的两组（`character-prompt` / `image-generation`）。
const _characterPrompt = AiSkillBundle(
  name: 'character-prompt',
  title: '用角色卡 / 画风卡写成品提示词',
  triggers: ['角色卡', '提示词'],
  resolvedRequired: ['prompt-engine'],
  missingRequired: [],
  skills: [
    AiSkillBundleItem(
      name: 'prompt-engine',
      tier: AiSkillTier.required,
      installed: true,
    ),
    AiSkillBundleItem(
      name: 'aesthetic-direction',
      tier: AiSkillTier.defaultTier,
      installed: true,
    ),
    AiSkillBundleItem(
      name: 'three-view-prompt',
      tier: AiSkillTier.defaultTier,
      installed: true,
    ),
    AiSkillBundleItem(
      name: 'style-reverse',
      tier: AiSkillTier.optional,
      installed: true,
    ),
    AiSkillBundleItem(
      name: 'card-writer',
      tier: AiSkillTier.optional,
    ),
  ],
);

const _characterAssets = AiSkillBundle(
  name: 'character-assets',
  title: '角色设定图与训练集',
  resolvedRequired: ['three-view-prompt'],
  missingRequired: ['anima-*'],
  skills: [
    AiSkillBundleItem(
      name: 'three-view-prompt',
      tier: AiSkillTier.required,
      installed: true,
    ),
    AiSkillBundleItem(name: 'anima-*', tier: AiSkillTier.required),
    AiSkillBundleItem(
      name: 'part-asset-sheet',
      tier: AiSkillTier.defaultTier,
      installed: true,
    ),
  ],
);

Widget _host(AiWorkspaceStore store, Widget child) => ChangeNotifierProvider.value(
  value: store,
  child: MaterialApp(
    theme: AppTheme.build(Brightness.light),
    home: Scaffold(body: child),
  ),
);

void main() {
  group('模型层：三档与「将启用」判据', () {
    test('必载 > 默认 > 可选；必载项不受勾选影响', () {
      expect(_characterPrompt.skills[0].tier, AiSkillTier.required);
      expect(_characterPrompt.requiredNames, ['prompt-engine']);
      expect(
        _characterPrompt.enabledFor(const []),
        contains('prompt-engine'),
        reason: '一个都没勾也照样启用必载',
      );
      expect(
        _characterPrompt.enabledFor(const ['style-reverse']),
        ['prompt-engine', 'style-reverse'],
        reason: '顺序：必载 → 默认（勾了的）→ 可选（勾了的）',
      );
    });

    test('必载的通配条目只能按"本机有没有"判', () {
      const anima = AiSkillBundleItem(
        name: 'anima-*',
        tier: AiSkillTier.required,
      );
      expect(anima.isPattern, isTrue);
      expect(
        anima.installed,
        isFalse,
        reason: '通配条目的 installed 恒为假：装没装由后端的 missingRequired 说',
      );
      expect(
        anima.missingRequired,
        isTrue,
        reason: '没有 installed 就算缺 —— 但界面要按 isPattern 跳过这一句',
      );
    });

    test('随 Run 发送的组合勾选带上用户改动，默认项全取消也能如实传下去', () {
      final store = _storeWith(const [_characterPrompt, _characterAssets]);
      expect(store.bundleChoicesForRun(), {
        'character-prompt': ['aesthetic-direction', 'three-view-prompt'],
        'character-assets': ['part-asset-sheet'],
      });
      expect(store.toggleBundleSkill('character-prompt', 'style-reverse'), isTrue);
      expect(store.toggleBundleSkill('character-prompt', 'aesthetic-direction'), isTrue);
      expect(store.toggleBundleSkill('character-prompt', 'three-view-prompt'), isTrue);
      expect(store.bundleChoicesForRun()['character-prompt'], ['style-reverse']);
      // 必载项改不动，也不靠客户端把它塞进勾选表（后端按出厂定义无条件补）。
      expect(store.toggleBundleSkill('character-prompt', 'prompt-engine'), isFalse);
      expect(store.chosenFor('character-prompt'), isNot(contains('prompt-engine')));
    });

    test('通配条目不进启用名单，改成后端展开的真名', () {
      // `anima-prompting` 那一组：`anima-*` 在**默认**档，本机装了 2 份。
      const bundle = AiSkillBundle(
        name: 'anima-prompting',
        skills: [
          AiSkillBundleItem(
            name: 'anima-*',
            tier: AiSkillTier.defaultTier,
            expansion: ['anima-prompt', 'anima-scene-prompt'],
          ),
        ],
      );
      final enabled = bundle.enabledFor(const []);
      expect(
        enabled,
        ['anima-prompt', 'anima-scene-prompt'],
        reason: '默认档的通配"装了几份就启用几份"，取消不掉，也不用勾',
      );
      expect(
        enabled.where((n) => n.contains('*')),
        isEmpty,
        reason: '`anima-*` 不是一份 skill，进预览只会显示成"本机没有"的红条',
      );
      expect(bundle.enabledFor(const []), bundle.enabledFor(const ['anima-*']),
          reason: '用户勾不勾这一行，结果都一样');
    });
  });

  group('组合编辑器', () {
    testWidgets('窄窗口单栏：三档名单都在，「将启用的 skill」按勾选算', (tester) async {
      tester.view.physicalSize = const Size(520, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final store = _storeWith(const [_characterPrompt, _characterAssets]);
      await tester.pumpWidget(
        _host(store, const SkillBundleEditorDialog(initialBundle: 'character-prompt')),
      );
      await tester.pumpAndSettle();

      // 三档小标题
      expect(find.text('必载'), findsOneWidget);
      expect(find.text('默认'), findsOneWidget);
      expect(find.text('可选'), findsOneWidget);
      // 出厂默认：必载 + 默认两档都勾着 → 3 份
      expect(find.text('3 份'), findsOneWidget);
      final preview = find.byKey(const Key('skill-bundle-preview'));
      expect(preview, findsOneWidget);
      for (final name in ['prompt-engine', 'aesthetic-direction', 'three-view-prompt']) {
        expect(
          find.descendant(of: preview, matching: find.text(name)),
          findsOneWidget,
          reason: '$name 在出厂默认下会启用',
        );
      }
      expect(
        find.descendant(of: preview, matching: find.text('style-reverse')),
        findsNothing,
        reason: '可选项目默认不启用',
      );
    });

    testWidgets('勾上可选项 → 预览里当场多一份；取消默认项 → 当场少一份', (tester) async {
      tester.view.physicalSize = const Size(520, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final store = _storeWith(const [_characterPrompt, _characterAssets]);
      await tester.pumpWidget(
        _host(store, const SkillBundleEditorDialog(initialBundle: 'character-prompt')),
      );
      await tester.pumpAndSettle();
      final preview = find.byKey(const Key('skill-bundle-preview'));

      await tester.tap(
        find.byKey(const ValueKey('bundle-item-character-prompt-style-reverse')),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: preview, matching: find.text('style-reverse')),
        findsOneWidget,
        reason: '勾上之后就出现在「将启用的 skill」里',
      );
      expect(find.text('4 份'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('bundle-item-character-prompt-aesthetic-direction')),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: preview, matching: find.text('aesthetic-direction')),
        findsNothing,
        reason: '取消之后当场从预览里消失',
      );
    });

    testWidgets('必载项点不动（勾选框置灰、勾选不丢）', (tester) async {
      tester.view.physicalSize = const Size(520, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final store = _storeWith(const [_characterPrompt]);
      await tester.pumpWidget(
        _host(store, const SkillBundleEditorDialog(initialBundle: 'character-prompt')),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('bundle-item-character-prompt-prompt-engine')),
      );
      await tester.pumpAndSettle();
      expect(
        store.chosenFor('character-prompt'),
        isNot(contains('prompt-engine')),
        reason: '必载项不在"用户勾选"里',
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('skill-bundle-preview')),
          matching: find.text('prompt-engine'),
        ),
        findsOneWidget,
        reason: '点不掉：预览里仍然有它',
      );
    });

    testWidgets('必载里本机缺一份 → 当场说出来，不是假装这一组完整', (tester) async {
      tester.view.physicalSize = const Size(520, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final store = _storeWith(const [_characterPrompt, _characterAssets]);
      await tester.pumpWidget(
        _host(store, const SkillBundleEditorDialog(initialBundle: 'character-assets')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('必载的 本机没有：anima-*'), findsOneWidget);

      // 换一组：那一组的组合名在左边一栏
      await tester.tap(find.byKey(const ValueKey('bundle-pick-character-prompt')));
      await tester.pumpAndSettle();
      expect(find.textContaining('必载的 本机没有'), findsNothing);
    });
  });

  group('「将启用的 skill」预览', () {
    testWidgets('本机没有的那份用错误色标出来', (tester) async {
      await tester.pumpWidget(
        _host(
          _storeWith(const [_characterPrompt]),
          Theme(
            data: AppTheme.build(Brightness.light),
            child: SkillBundlePreview(
              bundle: _characterPrompt,
              chosen: const ['aesthetic-direction', 'three-view-prompt', 'style-reverse'],
              installed: const {
                'prompt-engine': true,
                'aesthetic-direction': true,
                // three-view-prompt / style-reverse 本机没有
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('three-view-prompt（本机没有）'), findsOneWidget);
      expect(find.text('style-reverse（本机没有）'), findsOneWidget);
      expect(find.text('prompt-engine'), findsOneWidget);
    });
  });
}

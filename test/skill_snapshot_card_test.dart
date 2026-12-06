// `load_skill` 的**快照卡**回归（2026-12-01）。
//
// 现象：工具卡上的 `load_skill` 只有一句 400 字的 `preview`，而它的正文是包在
// `<skill_content>` 里的整份规则 —— 卡片看上去与"读了个配置文件"没区别，事后分不清
// 这次加载的是哪一份、哪一版（同名 skill 可能被用户的版本覆盖或改过）。
//
// 防线：后端在工具结果里带 `skillSnapshot`（名字 / 描述 / 版本 / 来源 / 指纹 / 字数 /
// 附带文件 / 正文开头），并把它一并落进 `tool_result` 块 —— 这里钉住两条读入路
// （实时事件与重开 App 之后的历史回放）都能把它解析出来，且别的工具不受影响。
//
// 2026-12-04 用户反馈"截断的返回结果对用户还有什么意义"：卡片上只留
// `技能名 · 来源 · 版本 · 字数` 一行，`excerpt` 仍随快照来但界面不画，
// 正文 / 指纹 / 附带文件都进详情弹窗（见 `ai_message_render_test.dart` 的「点开才看正文」）。

import 'package:flutter_test/flutter_test.dart';
import 'package:viewer/models/ai_models.dart';

/// 后端 `SkillBody::snapshot_card` 给的那一份（键名照抄 `server-rs/src/ai/skills.rs`）。
Map<String, dynamic> _snapshotJson() => {
  'name': 'anima-prompt',
  'description': '把模糊输入转成 Anima 优化的 Danbooru-tag prompt',
  'whenToUse': '用户要出 Anima 生图时',
  'version': '2.2.0',
  'source': 'builtin',
  'digest': '0123456789abcdef',
  'dir': r'D:\ComfyHub\skills\builtin\anima-prompt',
  'chars': 23145,
  'files': [
    {'path': 'references/tags.md', 'size': 4096},
    {'path': 'references/negative.md', 'size': 700},
  ],
  'excerpt': '# Anima 提示词\n\n先找 erotic-core…',
};

void main() {
  test('结构化结果里的快照：字段原样解析，摘要行给人话', () {
    final card = AiSkillSnapshot.of({'skillSnapshot': _snapshotJson()});

    expect(card, isNotNull);
    expect(card!.name, 'anima-prompt');
    expect(card.versionLabel, 'v2.2.0');
    expect(card.sourceLabel, '内置');
    expect(card.sizeLabel, '2.3 万字', reason: '字数按字符算，上万给"万字"');
    expect(card.filesLabel, '2 个附带文件');
    expect(card.files.first.path, 'references/tags.md');
    expect(card.files.first.sizeLabel, '4.0 KB');
    expect(card.excerpt, contains('erotic-core'));
    expect(
      card.summaryLine,
      'anima-prompt · 内置 · v2.2.0 · 2.3 万字',
      reason: '卡片只画这一行：哪一份、从哪来、哪一版、多大',
    );
    expect(
      card.scaleLine,
      '2.3 万字 · 2 个附带文件 · 指纹 0123456789abcdef',
      reason: '指纹与附带文件收进详情，不再占卡片的位置',
    );
  });

  test('字数按量级：千字级精确到百位，不足一千精确到个位', () {
    expect(
      AiSkillSnapshot.fromJson({'name': 'a', 'chars': 9619}).sizeLabel,
      '9.6 千字',
    );
    expect(
      AiSkillSnapshot.fromJson({'name': 'a', 'chars': 47000}).sizeLabel,
      '4.7 万字',
    );
    expect(
      AiSkillSnapshot.fromJson({'name': 'a', 'chars': 120}).sizeLabel,
      '120 字',
    );
  });

  test('历史回放：快照落在 tool_result 块里，重开 App 之后那张卡还是快照卡', () {
    final parts = [
      AiMessagePart.fromJson({
        'type': 'tool_call',
        'toolCallId': 'call_skill',
        'jsonPayload': '{"name":"load_skill","arguments":"{\\"name\\":\\"anima-prompt\\"}"}',
      }),
      AiMessagePart.fromJson({
        'type': 'tool_result',
        'toolCallId': 'call_skill',
        'text': '<skill_content name="anima-prompt" version="2.2.0">…</skill_content>',
        'jsonPayload': {
          'name': 'load_skill',
          'ok': true,
          'skillSnapshot': _snapshotJson(),
        },
      }),
    ];

    final calls = AiToolCallState.listFromParts(parts);

    expect(calls.length, 1);
    expect(calls.single.status, AiToolCallStatus.ok);
    expect(calls.single.hasSkillSnapshot, isTrue);
    expect(calls.single.skillSnapshot!.name, 'anima-prompt');
    expect(
      calls.single.resultText,
      startsWith('<skill_content'),
      reason: '结果正文照旧整份给出来（快照卡不替代调用结果）',
    );
  });

  test('别的工具没有快照：照旧是普通工具卡', () {
    final parts = [
      AiMessagePart.fromJson({
        'type': 'tool_call',
        'toolCallId': 'call_read',
        'jsonPayload': '{"name":"read_file","arguments":"{}"}',
      }),
      AiMessagePart.fromJson({
        'type': 'tool_result',
        'toolCallId': 'call_read',
        'text': '# 标题',
        'jsonPayload': {'name': 'read_file', 'ok': true},
      }),
    ];

    final calls = AiToolCallState.listFromParts(parts);

    expect(calls.single.hasSkillSnapshot, isFalse);
    expect(calls.single.skillSnapshot, isNull);
  });

  test('快照缺名字 / 不是对象：当作没有，不造一张空卡片', () {
    expect(
      AiSkillSnapshot.of({
        'skillSnapshot': {'version': '1.0.0'},
      }),
      isNull,
    );
    expect(AiSkillSnapshot.of({'skillSnapshot': '{}'}), isNull);
    expect(AiSkillSnapshot.of(null), isNull);
  });

  test('没有版本的 skill：版本那一格不画（不写"vnull"）', () {
    final card = AiSkillSnapshot.fromJson({'name': 'my-skill', 'chars': 120});
    expect(card.versionLabel, '');
    expect(card.sizeLabel, '120 字');
    expect(card.filesLabel, '', reason: '平铺技能没有附带文件');
  });
}

// 模型能力编辑弹窗的「上下文窗口 / 输出上限」字段（2026-12-21）。
//
// 真库里 40 个自定义网关模型一个都没声明 context_window，全部吃 128K 默认值；
// 这两个字段以前只能靠接口声明 / 内置目录预填，用户改不了。现在编辑弹窗可以手填。
import 'package:flutter_test/flutter_test.dart';

import 'package:viewer/models/ai_models.dart';
import 'package:viewer/pages/ai_provider_dialogs.dart';

void main() {
  test('AiModelEdit.copy 保留并更新上下文窗口 / 输出上限', () {
    const model = AiModel(
      providerId: 'p',
      id: 'm',
      displayName: 'M',
      contextWindow: 128000,
      maxOutputTokens: 4096,
    );
    final kept = AiModelEdit.copy(model, tools: true);
    expect(kept.contextWindow, 128000);
    expect(kept.maxOutputTokens, 4096);

    final updated = AiModelEdit.copy(
      model,
      contextWindow: 200000,
      maxOutputTokens: 8192,
      manual: true,
    );
    expect(updated.contextWindow, 200000);
    expect(updated.maxOutputTokens, 8192);
    expect(updated.capabilitySource, 'manual');

    final cleared = AiModelEdit.copy(
      model,
      clearContextWindow: true,
      clearMaxOutputTokens: true,
    );
    expect(cleared.contextWindow, isNull);
    expect(cleared.maxOutputTokens, isNull);
    expect(cleared.toJson().containsKey('contextWindow'), isFalse);
    expect(cleared.toJson().containsKey('maxOutputTokens'), isFalse);
  });
}

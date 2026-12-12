import 'package:material_ui/material_ui.dart';

import '../core/theme.dart';
import '../models/ai_models.dart';
import '../widgets/m3.dart';

/// 一条说明 / 错误：MD3 语义容器底 + 对应前景色（**不叠透明度、不画半透明描边**）。
///
/// 列表、详情、「凭据」与对话框共用这一份 —— 以前它是页面文件里的私有
/// `_Note`，拆文件之后只能提成公开组件（视觉与文案一个字都没改）。
/// 2026-12-12 起视觉换成 [M3Note]：原来的 `color.withValues(alpha: 0.08)` 叠 +
/// `alpha: 0.35` 描边在浅色白卡上只差 2~5 个 tone，边界直接消失
/// （`ui-conventions.md` §10）。
class AiNote extends StatelessWidget {
  final String text;
  final bool error;
  const AiNote({super.key, required this.text, required this.error});

  @override
  Widget build(BuildContext context) {
    return M3Note(
      text: text,
      kind: error ? M3NoteKind.error : M3NoteKind.info,
      clampLines: false,
    );
  }
}

/// 绿点 = 已配置，红点 = 缺失，灰点 = 由环境变量提供（只读）。
class AiCredentialDot extends StatelessWidget {
  final AiCredentialStatus status;
  const AiCredentialDot({super.key, required this.status});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = !status.configured
        ? theme.colorScheme.error
        : (status.source == 'env'
              // 凭据来源是"环境变量"时用中性色，否则是"已就绪" → 语义成功色。
              // 不再写 `Colors.green`：浅色白底上只有约 2.8:1，且与别处 green 不同档。
              ? theme.colorScheme.outline
              : AppColors.of(context).success);
    return Tooltip(
      message: status.label,
      child: Icon(Icons.circle, size: 10, color: color),
    );
  }
}

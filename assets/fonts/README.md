# Google Sans

界面英文 / 拉丁文字的默认字体。字体由 Google 设计，按 SIL Open Font License 1.1
发布（见同目录 `OFL.txt`；商标说明见 `TRADEMARKS.md`）。

## 文件

共 8 个静态字重，覆盖常规与斜体：

| 字重 | 常规 | 斜体 |
| --- | --- | --- |
| 400 | `GoogleSans-Regular.ttf` | `GoogleSans-Italic.ttf` |
| 500 | `GoogleSans-Medium.ttf` | `GoogleSans-MediumItalic.ttf` |
| 600 | `GoogleSans-SemiBold.ttf` | `GoogleSans-SemiBoldItalic.ttf` |
| 700 | `GoogleSans-Bold.ttf` | `GoogleSans-BoldItalic.ttf` |

来源为 Google Fonts 的 Google Sans v77 静态 TTF（2026-12-18 获取）：

- 字体信息：<https://fonts.google.com/specimen/Google+Sans>
- OFL 原文：<https://github.com/google/fonts/blob/main/ofl/googlesans/OFL.txt>

## 裁剪范围

Google Sans 官方静态 TTF 每个约 2 MB，且含大量界面用不到的文字。这里用
`fonttools` 4.62.1 的 `pyftsubset` 保留了拉丁 / 符号区与完整 OpenType 排版特性
（`--layout-features=*`、保留 name / cmap / OS/2 等表），每个文件约 150 KB。

保留的 Unicode 范围：

```text
U+0000-024F, U+0250-02FF, U+0300-036F, U+0370-03FF, U+0400-04FF,
U+1E00-1EFF, U+2000-206F, U+2070-209F, U+20A0-20CF, U+2100-214F,
U+2150-218F, U+2190-21FF, U+2200-22FF, U+2300-23FF, U+2460-24FF,
U+25A0-25FF, U+2600-26FF, U+2700-27BF, U+2C60-2C7F, U+A720-A7FF, U+FB00-FB06
```

裁剪后的字体**不含中文字形**，中文继续由 `lib/core/theme.dart` 的
`AppTheme.cjkFallback` 接手。更新字体时 8 个文件要一起替换，并在
`pubspec.yaml` 保持每个字重 + `style: italic` 的登记。

part of 'ai_home_page.dart';

/// 只给回归用例验证"A2UI 不可用时退回原生视图"，运行时始终为 false。
@visibleForTesting
bool debugForceA2uiFailure = false;

/// 受控 A2UI 的通用宿主：组件树只发一次，数据变化只发 `updateDataModel`。
///
/// 初始化、创建或更新失败时退回 [fallback]。退回时拿到的始终是同一份业务
/// 数据渲染出来的原生视图，不把空 surface 留给界面。
class _A2uiHost extends StatefulWidget {
  final String surfaceId;
  final a2ui_flutter.CatalogImplementation catalog;
  final List<Map<String, Object?>> components;
  final Map<String, Object?> data;
  final Widget fallback;
  final String debugLabel;
  final Key? surfaceKey;

  const _A2uiHost({
    required this.surfaceId,
    required this.catalog,
    required this.components,
    required this.data,
    required this.fallback,
    required this.debugLabel,
    this.surfaceKey,
  });

  @override
  State<_A2uiHost> createState() => _A2uiHostState();
}

class _A2uiHostState extends State<_A2uiHost> {
  a2ui.MessageProcessor<a2ui_flutter.ComponentImplementation>? _processor;
  a2ui.SurfaceModel<a2ui_flutter.ComponentImplementation>? _surface;
  String? _lastData;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  void _disposeProcessor() {
    _processor?.dispose();
    _processor = null;
    _surface = null;
  }

  void _start() {
    _disposeProcessor();
    a2ui.MessageProcessor<a2ui_flutter.ComponentImplementation>? processor;
    try {
      if (debugForceA2uiFailure) {
        throw StateError('测试强制 A2UI 初始化失败');
      }
      processor = a2ui.MessageProcessor<a2ui_flutter.ComponentImplementation>(
        catalogs: [widget.catalog],
        defaultVersion: a2ui.A2uiProtocolVersion.v1_0,
      );
      processor.processMessages([
        {
          'version': '1.0',
          'createSurface': {
            'surfaceId': widget.surfaceId,
            'catalogId': widget.catalog.id,
            'components': widget.components,
            'dataModel': widget.data,
          },
        },
      ]);
      final surface = processor.model.getSurface(widget.surfaceId);
      if (surface == null) throw StateError('surface 没有创建成功');
      _processor = processor;
      _surface = surface;
      _lastData = jsonEncode(widget.data);
      _failed = false;
    } catch (error) {
      processor?.dispose();
      _processor = null;
      _surface = null;
      _lastData = null;
      _failed = true;
      debugPrint('[${widget.debugLabel}] 初始化失败，退回原生视图：$error');
    }
  }

  void _fail(Object error) {
    debugPrint('[${widget.debugLabel}] 更新失败，退回原生视图：$error');
    _disposeProcessor();
    _lastData = null;
    _failed = true;
  }

  @override
  void didUpdateWidget(covariant _A2uiHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.catalog != widget.catalog ||
        oldWidget.surfaceId != widget.surfaceId ||
        !identical(oldWidget.components, widget.components)) {
      _start();
      return;
    }
    if (_failed || _processor == null) return;
    final next = jsonEncode(widget.data);
    if (next == _lastData) return;
    try {
      _processor!.processMessages([
        {
          'version': '1.0',
          'updateDataModel': {
            'surfaceId': widget.surfaceId,
            'path': '/',
            'value': widget.data,
          },
        },
      ]);
      _lastData = next;
    } catch (error) {
      _fail(error);
    }
  }

  @override
  void dispose() {
    _disposeProcessor();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final surface = _surface;
    if (_failed || surface == null) return widget.fallback;
    return a2ui_flutter.A2uiSurface(
      key: widget.surfaceKey,
      surface: surface,
    );
  }
}

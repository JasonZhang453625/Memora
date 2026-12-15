import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

/// The official Action Button runs in an offline, display-only surface. Input,
/// validation and the network request stay in Flutter.
class RedeemAction extends StatefulWidget {
  const RedeemAction({
    super.key,
    required this.page,
    required this.panel,
    required this.label,
    required this.onTap,
    required this.done,
  });
  final GlobalKey page, panel;
  final String label;
  final VoidCallback? onTap;
  final bool done;

  @override
  State<RedeemAction> createState() => RedeemActionState();
}

class RedeemActionState extends State<RedeemAction> {
  final _portal = OverlayPortalController();
  InAppWebViewController? _web;
  String? _html;
  double? _anchor;
  bool _ready = false;
  bool _started = false;
  Completer<void>? _finished;

  @override
  void initState() {
    super.initState();
    if (!kIsWeb && Platform.isAndroid) _load();
  }

  Future<void> _load() async {
    final html = await rootBundle.loadString('assets/redeem/action.html');
    if (!mounted ||
        widget.onTap == null ||
        MediaQuery.disableAnimationsOf(context)) {
      return;
    }
    _html = html;
    _portal.show();
  }

  Future<void> _run(String command) async {
    try {
      await _web?.evaluateJavascript(source: 'window.action.$command;void 0');
    } catch (_) {
      // A renderer failure must not change the outcome of a redemption.
      _fallback();
    }
  }

  void _fallback() {
    if (!mounted) return;
    _portal.hide();
    setState(() => _ready = false);
    _finish();
  }

  void _finish() {
    if (_finished?.isCompleted == false) _finished!.complete();
  }

  Future<void> start() async {
    _started = _ready;
    if (_started) {
      // sweepFrom samples the center on click. Wait for the keyboard inset
      // to settle before clicking, while the actual request runs immediately.
      final view = View.of(context);
      final elapsed = Stopwatch()..start();
      while (mounted &&
          view.viewInsets.bottom > 0 &&
          elapsed.elapsedMilliseconds < 600) {
        await WidgetsBinding.instance.endOfFrame;
      }
      await WidgetsBinding.instance.endOfFrame;
      if (mounted && _started) {
        await _run('position($_anchor);window.action.start()');
      }
    } else if (_portal.isShowing) {
      _portal.hide();
    }
  }

  void fail() {
    if (_started) unawaited(_run('fail()'));
    _started = false;
  }

  static Future<String> _picture(GlobalKey key) async {
    final box =
        key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (box == null || !box.attached) return '';
    final image = await box.toImage(pixelRatio: 2);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data == null ? '' : base64Encode(data.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  }

  Future<void> succeed(Duration backdropTransition) async {
    if (MediaQuery.disableAnimationsOf(context)) return;
    if (!_started || !_ready) {
      await Future<void>.delayed(const Duration(milliseconds: 950));
      return;
    }
    final finished = _finished = Completer<void>();
    // Wait for the membership illustration to finish cross-fading.
    await Future<void>.delayed(backdropTransition);
    if (!mounted) return;
    try {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      // Only the membership page and the masked, disabled form are sampled.
      final frames = await Future.wait([
        _picture(widget.page),
        _picture(widget.panel),
      ]);
      if (!mounted) return;
      await _run('succeed(...${jsonEncode(frames)})');
      await finished.future.timeout(
        const Duration(seconds: 6),
        onTimeout: () {},
      );
    } catch (_) {
      _fallback();
    }
  }

  @override
  void dispose() {
    _finish();
    super.dispose();
  }

  Widget _overlay(BuildContext context, OverlayChildLayoutInfo info) {
    final center = MatrixUtils.transformPoint(
      info.childPaintTransform,
      info.childSize.center(Offset.zero),
    );
    // Move the texture with Flutter's sheet and keyboard in the same frame.
    // Sending each intermediate position over the JS bridge leaves the button
    // floating over the membership page until Chromium presents its next frame.
    final height = info.overlaySize.height;
    final view = View.of(context);
    final restingY =
        height -
        view.viewPadding.bottom / view.devicePixelRatio -
        24 -
        info.childSize.height / 2;
    final y = restingY / height;
    if (_anchor != y) {
      _anchor = y;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _ready && y == _anchor) unawaited(_run('position($y)'));
      });
    }
    return Positioned.fill(
      child: Transform.translate(
        offset: Offset(0, center.dy - restingY),
        child: IgnorePointer(
          child: ExcludeSemantics(
            child: InAppWebView(
              initialData: InAppWebViewInitialData(data: _html!),
              initialSettings: InAppWebViewSettings(
                transparentBackground: true,
                useHybridComposition: false,
                supportZoom: false,
                textZoom: 100,
                blockNetworkLoads: true,
                allowFileAccess: false,
                allowContentAccess: false,
                disableContextMenu: true,
                useOnRenderProcessGone: true,
              ),
              onRenderProcessGone: (_, _) => _fallback(),
              onWebViewCreated: (controller) {
                _web = controller;
                controller.addJavaScriptHandler(
                  handlerName: 'redeemVisual',
                  callback: (args) {
                    if (!mounted) return null;
                    if (args.firstOrNull == 'finished') _finish();
                    return null;
                  },
                );
              },
              onLoadStop: (controller, _) async {
                if (!mounted) return;
                final zh = Localizations.localeOf(context).languageCode == 'zh';
                final dark = Theme.of(context).brightness == Brightness.dark;
                final loaded = await controller.evaluateJavascript(
                  source:
                      'if(window.action){action.init($zh,$dark);action.position($_anchor);true}else{false}',
                );
                if (!mounted || !_portal.isShowing || loaded != true) return;
                setState(() => _ready = true);
                await _run('position($_anchor)');
              },
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return OverlayPortal.overlayChildLayoutBuilder(
      controller: _portal,
      overlayChildBuilder: _overlay,
      child: Center(
        child: SizedBox(
          height: 48,
          width: 176,
          child: Semantics(
            liveRegion: true,
            label: widget.label,
            button: true,
            enabled: widget.onTap != null,
            onTap: widget.onTap,
            excludeSemantics: true,
            child: GestureDetector(
              key: const ValueKey('redeem-code-submit'),
              behavior: HitTestBehavior.opaque,
              onTap: widget.onTap,
              child: _ready
                  ? const SizedBox.expand()
                  : FilledButton.icon(
                      onPressed: widget.onTap,
                      icon: Icon(
                        widget.done ? Icons.check : Icons.arrow_forward_rounded,
                      ),
                      label: Text(widget.label),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

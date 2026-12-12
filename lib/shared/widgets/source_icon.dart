import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../data/models/passage.dart';
import '../../data/models/source_platform.dart';

/// Semantic source icon kind covering every [SourcePlatform] plus specific
/// local memory subtypes (AI chat, image, PDF/document, and text note).
enum SourceIconKind {
  web,
  local,
  x,
  wechat,
  zhihu,
  bilibili,
  xiaohongshu,
  localChat,
  localImage,
  localPdf,
  localNote;

  SourcePlatform get platform {
    switch (this) {
      case SourceIconKind.web:
        return SourcePlatform.web;
      case SourceIconKind.x:
        return SourcePlatform.x;
      case SourceIconKind.wechat:
        return SourcePlatform.wechat;
      case SourceIconKind.zhihu:
        return SourcePlatform.zhihu;
      case SourceIconKind.bilibili:
        return SourcePlatform.bilibili;
      case SourceIconKind.xiaohongshu:
        return SourcePlatform.xiaohongshu;
      case SourceIconKind.local:
      case SourceIconKind.localChat:
      case SourceIconKind.localImage:
      case SourceIconKind.localPdf:
      case SourceIconKind.localNote:
        return SourcePlatform.local;
    }
  }

  static SourceIconKind fromPlatform(SourcePlatform platform) {
    switch (platform) {
      case SourcePlatform.web:
        return SourceIconKind.web;
      case SourcePlatform.local:
        return SourceIconKind.local;
      case SourcePlatform.x:
        return SourceIconKind.x;
      case SourcePlatform.wechat:
        return SourceIconKind.wechat;
      case SourcePlatform.zhihu:
        return SourceIconKind.zhihu;
      case SourcePlatform.bilibili:
        return SourceIconKind.bilibili;
      case SourcePlatform.xiaohongshu:
        return SourceIconKind.xiaohongshu;
    }
  }

  static SourceIconKind fromArticle(Article article) {
    if (article.source != SourcePlatform.local) {
      return fromPlatform(article.source);
    }
    if (article.url.startsWith('memora://chat/')) {
      return SourceIconKind.localChat;
    }
    if (article.isLocalImage) {
      return SourceIconKind.localImage;
    }
    if (article.isLocalPdf || article.isLocalAttachment) {
      return SourceIconKind.localPdf;
    }
    return SourceIconKind.localNote;
  }
}

/// Renders crisp, scalable vector brand logos and semantic local-memory icons
/// on a 24x24 coordinate grid without external SVG dependencies.
class SourceIcon extends StatelessWidget {
  final SourceIconKind kind;
  final double size;
  final Color? color;

  const SourceIcon({
    super.key,
    required this.kind,
    this.size = 18,
    this.color,
  });

  factory SourceIcon.platform(
    SourcePlatform platform, {
    Key? key,
    double size = 18,
    Color? color,
  }) =>
      SourceIcon(
        key: key,
        kind: SourceIconKind.fromPlatform(platform),
        size: size,
        color: color,
      );

  factory SourceIcon.article(
    Article article, {
    Key? key,
    double size = 18,
    Color? color,
  }) =>
      SourceIcon(
        key: key,
        kind: SourceIconKind.fromArticle(article),
        size: size,
        color: color,
      );

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final resolvedColor = color ?? kind.platform.iconColor(isDark: isDark);
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _SourceIconPainter(kind: kind, color: resolvedColor),
      ),
    );
  }
}

class _SourceIconPainter extends CustomPainter {
  final SourceIconKind kind;
  final Color color;

  const _SourceIconPainter({required this.kind, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final scaleX = size.width / 24.0;
    final scaleY = size.height / 24.0;
    canvas.save();
    canvas.scale(scaleX, scaleY);

    switch (kind) {
      case SourceIconKind.wechat:
      case SourceIconKind.zhihu:
      case SourceIconKind.x:
      case SourceIconKind.bilibili:
      case SourceIconKind.xiaohongshu:
        final path = sourceIconBrandPath(kind);
        final paint = Paint()
          ..color = color
          ..style = PaintingStyle.fill
          ..isAntiAlias = true;
        canvas.drawPath(path, paint);
      case SourceIconKind.web:
        _paintWeb(canvas, color);
      case SourceIconKind.local:
        _paintLocalGeneric(canvas, color);
      case SourceIconKind.localChat:
        _paintLocalChat(canvas, color);
      case SourceIconKind.localImage:
        _paintLocalImage(canvas, color);
      case SourceIconKind.localPdf:
        _paintLocalPdf(canvas, color);
      case SourceIconKind.localNote:
        _paintLocalNote(canvas, color);
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SourceIconPainter oldDelegate) =>
      oldDelegate.kind != kind || oldDelegate.color != color;
}

/// Returns the cached 24x24 vector [Path] for brand platforms.
/// Visible for testing to verify all brand SVG paths parse cleanly.
Path sourceIconBrandPath(SourceIconKind kind) {
  return _brandPathCache.putIfAbsent(kind, () {
    final d = _brandSvgPaths[kind];
    if (d == null) return Path();
    return parseSvgPath(d);
  });
}

final Map<SourceIconKind, Path> _brandPathCache = {};

/// Official 24x24 Simple Icons brand vector paths.
const Map<SourceIconKind, String> _brandSvgPaths = {
  // WeChat — two overlapping speech bubbles with eyes
  SourceIconKind.wechat:
      'M8.691 2.188C3.891 2.188 0 5.476 0 9.53c0 2.212 1.17 4.203 3.002 5.55a.59.59 0 0 1 .213.665l-.39 1.48c-.019.07-.048.141-.048.213 0 .163.13.295.29.295a.326.326 0 0 0 .167-.054l1.903-1.114a.864.864 0 0 1 .717-.098 10.16 10.16 0 0 0 2.837.403c.276 0 .543-.027.811-.05-.857-2.578.157-4.972 1.932-6.446 1.703-1.415 3.882-1.98 5.853-1.838-.576-3.583-4.196-6.348-8.596-6.348zM5.785 5.991c.642 0 1.162.529 1.162 1.18a1.17 1.17 0 0 1-1.162 1.178A1.17 1.17 0 0 1 4.623 7.17c0-.651.52-1.18 1.162-1.18zm5.813 0c.642 0 1.162.529 1.162 1.18a1.17 1.17 0 0 1-1.162 1.178 1.17 1.17 0 0 1-1.162-1.178c0-.651.52-1.18 1.162-1.18zm5.34 2.867c-1.797-.052-3.746.512-5.28 1.786-1.72 1.428-2.687 3.72-1.78 6.22.942 2.453 3.666 4.229 6.884 4.229.826 0 1.622-.12 2.361-.336a.722.722 0 0 1 .598.082l1.584.926a.272.272 0 0 0 .14.047c.134 0 .24-.111.24-.247 0-.06-.023-.12-.038-.177l-.327-1.233a.582.582 0 0 1-.023-.156.49.49 0 0 1 .201-.398C23.024 18.48 24 16.82 24 14.98c0-3.21-2.931-5.837-6.656-6.088V8.89c-.135-.01-.27-.027-.407-.03zm-2.53 3.274c.535 0 .969.44.969.982a.976.976 0 0 1-.969.983.976.976 0 0 1-.969-.983c0-.542.434-.982.97-.982zm4.844 0c.535 0 .969.44.969.982a.976.976 0 0 1-.969.983.976.976 0 0 1-.969-.983c0-.542.434-.982.969-.982z',

  // Zhihu — rounded square with "知" glyph
  SourceIconKind.zhihu:
      'M5.721 0C2.251 0 0 2.25 0 5.719V18.28C0 21.751 2.252 24 5.721 24h12.56C21.751 24 24 21.75 24 18.281V5.72C24 2.249 21.75 0 18.281 0zm1.964 4.078c-.271.73-.5 1.434-.68 2.11h4.587c.545-.006.445 1.168.445 1.171H9.384a58.104 58.104 0 01-.112 3.797h2.712c.388.023.393 1.251.393 1.266H9.183a9.223 9.223 0 01-.408 2.102l.757-.604c.452.456 1.512 1.712 1.906 2.177.473.681.063 2.081.063 2.081l-2.794-3.382c-.653 2.518-1.845 3.607-1.845 3.607-.523.468-1.58.82-2.64.516 2.218-1.73 3.44-3.917 3.667-6.497H4.491c0-.015.197-1.243.806-1.266h2.71c.024-.32.086-3.254.086-3.797H6.598c-.136.406-.158.447-.268.753-.594 1.095-1.603 1.122-1.907 1.155.906-1.821 1.416-3.6 1.591-4.064.425-1.124 1.671-1.125 1.671-1.125zM13.078 6h6.377v11.33h-2.573l-2.184 1.373-.401-1.373h-1.219zm1.313 1.219v8.86h.623l.263.937 1.455-.938h1.456v-8.86z',

  // X (formerly Twitter) — official X Corp double-stroke X mark
  SourceIconKind.x:
      'M14.234 10.162 22.977 0h-2.072l-7.591 8.824L7.251 0H.258l9.168 13.343L.258 24H2.33l8.016-9.318L16.749 24h6.993zm-2.837 3.299-.929-1.329L3.076 1.56h3.182l5.965 8.532.929 1.329 7.754 11.09h-3.182z',

  // Bilibili — iconic little TV with antennae and eyes
  SourceIconKind.bilibili:
      'M17.813 4.653h.854c1.51.054 2.769.578 3.773 1.574 1.004.995 1.524 2.249 1.56 3.76v7.36c-.036 1.51-.556 2.769-1.56 3.773s-2.262 1.524-3.773 1.56H5.333c-1.51-.036-2.769-.556-3.773-1.56S.036 18.858 0 17.347v-7.36c.036-1.511.556-2.765 1.56-3.76 1.004-.996 2.262-1.52 3.773-1.574h.774l-1.174-1.12a1.234 1.234 0 0 1-.373-.906c0-.356.124-.658.373-.907l.027-.027c.267-.249.573-.373.92-.373.347 0 .653.124.92.373L9.653 4.44c.071.071.134.142.187.213h4.267a.836.836 0 0 1 .16-.213l2.853-2.747c.267-.249.573-.373.92-.373.347 0 .662.151.929.4.267.249.391.551.391.907 0 .355-.124.657-.373.906zM5.333 7.24c-.746.018-1.373.276-1.88.773-.506.498-.769 1.13-.786 1.894v7.52c.017.764.28 1.395.786 1.893.507.498 1.134.756 1.88.773h13.334c.746-.017 1.373-.275 1.88-.773.506-.498.769-1.129.786-1.893v-7.52c-.017-.765-.28-1.396-.786-1.894-.507-.497-1.134-.755-1.88-.773zM8 11.107c.373 0 .684.124.933.373.25.249.383.569.4.96v1.173c-.017.391-.15.711-.4.96-.249.25-.56.374-.933.374s-.684-.125-.933-.374c-.25-.249-.383-.569-.4-.96V12.44c0-.373.129-.689.386-.947.258-.257.574-.386.947-.386zm8 0c.373 0 .684.124.933.373.25.249.383.569.4.96v1.173c-.017.391-.15.711-.4.96-.249.25-.56.374-.933.374s-.684-.125-.933-.374c-.25-.249-.383-.569-.4-.96V12.44c.017-.391.15-.711.4-.96.249-.249.56-.373.933-.373Z',

  // Xiaohongshu / Rednote — official "小红书" stylized wordmark
  SourceIconKind.xiaohongshu:
      'M22.405 9.879c.002.016.01.02.07.019h.725a.797.797 0 0 0 .78-.972.794.794 0 0 0-.884-.618.795.795 0 0 0-.692.794c0 .101-.002.666.001.777zm-11.509 4.808c-.203.001-1.353.004-1.685.003a2.528 2.528 0 0 1-.766-.126.025.025 0 0 0-.03.014L7.7 16.127a.025.025 0 0 0 .01.032c.111.06.336.124.495.124.66.01 1.32.002 1.981 0 .01 0 .02-.006.023-.015l.712-1.545a.025.025 0 0 0-.024-.036zM.477 9.91c-.071 0-.076.002-.076.01a.834.834 0 0 0-.01.08c-.027.397-.038.495-.234 3.06-.012.24-.034.389-.135.607-.026.057-.033.042.003.112.046.092.681 1.523.787 1.74.008.015.011.02.017.02.008 0 .033-.026.047-.044.147-.187.268-.391.371-.606.306-.635.44-1.325.486-1.706.014-.11.021-.22.03-.33l.204-2.616.022-.293c.003-.029 0-.033-.03-.034zm7.203 3.757a1.427 1.427 0 0 1-.135-.607c-.004-.084-.031-.39-.235-3.06a.443.443 0 0 0-.01-.082c-.004-.011-.052-.008-.076-.008h-1.48c-.03.001-.034.005-.03.034l.021.293c.076.982.153 1.964.233 2.946.05.4.186 1.085.487 1.706.103.215.223.419.37.606.015.018.037.051.048.049.02-.003.742-1.642.804-1.765.036-.07.03-.055.003-.112zm3.861-.913h-.872a.126.126 0 0 1-.116-.178l1.178-2.625a.025.025 0 0 0-.023-.035l-1.318-.003a.148.148 0 0 1-.135-.21l.876-1.954a.025.025 0 0 0-.023-.035h-1.56c-.01 0-.02.006-.024.015l-.926 2.068c-.085.169-.314.634-.399.938a.534.534 0 0 0-.02.191.46.46 0 0 0 .23.378.981.981 0 0 0 .46.119h.59c.041 0-.688 1.482-.834 1.972a.53.53 0 0 0-.023.172.465.465 0 0 0 .23.398c.15.092.342.12.475.12l1.66-.001c.01 0 .02-.006.023-.015l.575-1.28a.025.025 0 0 0-.024-.035zm-6.93-4.937H3.1a.032.032 0 0 0-.034.033c0 1.048-.01 2.795-.01 6.829 0 .288-.269.262-.28.262h-.74c-.04.001-.044.004-.04.047.001.037.465 1.064.555 1.263.01.02.03.033.051.033.157.003.767.009.938-.014.153-.02.3-.06.438-.132.3-.156.49-.419.595-.765.052-.172.075-.353.075-.533.002-2.33 0-4.66-.007-6.991a.032.032 0 0 0-.032-.032zm11.784 6.896c0-.014-.01-.021-.024-.022h-1.465c-.048-.001-.049-.002-.05-.049v-4.66c0-.072-.005-.07.07-.07h.863c.08 0 .075.004.075-.074V8.393c0-.082.006-.076-.08-.076h-3.5c-.064 0-.075-.006-.075.073v1.445c0 .083-.006.077.08.077h.854c.075 0 .07-.004.07.07v4.624c0 .095.008.084-.085.084-.37 0-1.11-.002-1.304 0-.048.001-.06.03-.06.03l-.697 1.519s-.014.025-.008.036c.006.01.013.008.058.008 1.748.003 3.495.002 5.243.002.03-.001.034-.006.035-.033v-1.539zm4.177-3.43c0 .013-.007.023-.02.024-.346.006-.692.004-1.037.004-.014-.002-.022-.01-.022-.024-.005-.434-.007-.869-.01-1.303 0-.072-.006-.071.07-.07l.733-.003c.041 0 .081.002.12.015.093.025.16.107.165.204.006.431.002 1.153.001 1.153zm2.67.244a1.953 1.953 0 0 0-.883-.222h-.18c-.04-.001-.04-.003-.042-.04V10.21c0-.132-.007-.263-.025-.394a1.823 1.823 0 0 0-.153-.53 1.533 1.533 0 0 0-.677-.71 2.167 2.167 0 0 0-1-.258c-.153-.003-.567 0-.72 0-.07 0-.068.004-.068-.065V7.76c0-.031-.01-.041-.046-.039H17.93s-.016 0-.023.007c-.006.006-.008.012-.008.023v.546c-.008.036-.057.015-.082.022h-.95c-.022.002-.028.008-.03.032v1.481c0 .09-.004.082.082.082h.913c.082 0 .072.128.072.128V11.19s.003.117-.06.117h-1.482c-.068 0-.06.082-.06.082v1.445s-.01.068.064.068h1.457c.082 0 .076-.006.076.079v3.225c0 .088-.007.081.082.081h1.43c.09 0 .082.007.082-.08v-3.27c0-.029.006-.035.033-.035l2.323-.003c.098 0 .191.02.28.061a.46.46 0 0 1 .274.407c.008.395.003.79.003 1.185 0 .259-.107.367-.33.367h-1.218c-.023.002-.029.008-.028.033.184.437.374.871.57 1.303a.045.045 0 0 0 .04.026c.17.005.34.002.51.003.15-.002.517.004.666-.01a2.03 2.03 0 0 0 .408-.075c.59-.18.975-.698.976-1.313v-1.981c0-.128-.01-.254-.034-.38 0 .078-.029-.641-.724-.998z',
};

// ---------------------------------------------------------------------------
// Custom geometric vector icons (24x24 grid) for Web & Local memory subtypes
// ---------------------------------------------------------------------------

void _paintWeb(Canvas canvas, Color color) {
  final stroke = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2.0
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..isAntiAlias = true;

  // Outer globe circle
  canvas.drawCircle(const Offset(12, 12), 9.6, stroke);
  // Central meridian oval
  canvas.drawOval(
    Rect.fromCenter(center: const Offset(12, 12), width: 9.0, height: 19.2),
    stroke,
  );
  // Equator line
  canvas.drawLine(const Offset(2.6, 12), const Offset(21.4, 12), stroke);
  // Subtle upper & lower parallels
  final thinStroke = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.6
    ..strokeCap = StrokeCap.round
    ..isAntiAlias = true;
  canvas.drawLine(const Offset(4.2, 7.2), const Offset(19.8, 7.2), thinStroke);
  canvas.drawLine(
    const Offset(4.2, 16.8),
    const Offset(19.8, 16.8),
    thinStroke,
  );
}

void _paintLocalGeneric(Canvas canvas, Color color) {
  // Clean folder-inbox / local collection silhouette representing all local
  // memories (chats, notes, files, images).
  final fill = Paint()
    ..color = color
    ..style = PaintingStyle.fill
    ..isAntiAlias = true;

  final path = Path()
    ..moveTo(3.5, 4.5)
    ..lineTo(9.4, 4.5)
    ..quadraticBezierTo(10.5, 4.5, 11.2, 5.3)
    ..lineTo(12.4, 6.8)
    ..lineTo(20.5, 6.8)
    ..quadraticBezierTo(22.2, 6.8, 22.2, 8.5)
    ..lineTo(22.2, 18.2)
    ..quadraticBezierTo(22.2, 20.0, 20.4, 20.0)
    ..lineTo(3.6, 20.0)
    ..quadraticBezierTo(1.8, 20.0, 1.8, 18.2)
    ..lineTo(1.8, 6.3)
    ..quadraticBezierTo(1.8, 4.5, 3.5, 4.5)
    ..close();

  // Inner subtle memory card accent cut out via evenOdd
  path.fillType = PathFillType.evenOdd;
  path.addRRect(
    RRect.fromRectAndRadius(
      const Rect.fromLTWH(6.2, 10.6, 11.6, 1.9),
      const Radius.circular(0.95),
    ),
  );
  path.addRRect(
    RRect.fromRectAndRadius(
      const Rect.fromLTWH(6.2, 14.2, 7.8, 1.9),
      const Radius.circular(0.95),
    ),
  );

  canvas.drawPath(path, fill);
}

void _paintLocalChat(Canvas canvas, Color color) {
  // Speech bubble with bottom-left tail and three crisp message dots (evenOdd
  // cutout) — immediately recognizable as a chat/message memory.
  final fill = Paint()
    ..color = color
    ..style = PaintingStyle.fill
    ..isAntiAlias = true;

  final bubble = Path()
    ..fillType = PathFillType.evenOdd
    ..moveTo(5.6, 3.0)
    ..lineTo(18.4, 3.0)
    ..quadraticBezierTo(22.0, 3.0, 22.0, 6.6)
    ..lineTo(22.0, 14.4)
    ..quadraticBezierTo(22.0, 18.0, 18.4, 18.0)
    ..lineTo(9.8, 18.0)
    ..lineTo(5.2, 21.4)
    ..quadraticBezierTo(4.2, 22.1, 4.2, 20.9)
    ..lineTo(4.2, 17.8)
    ..quadraticBezierTo(2.0, 17.2, 2.0, 14.4)
    ..lineTo(2.0, 6.6)
    ..quadraticBezierTo(2.0, 3.0, 5.6, 3.0)
    ..close();

  // Three message dots inside bubble
  bubble.addOval(Rect.fromCircle(center: const Offset(7.6, 10.5), radius: 1.45));
  bubble.addOval(Rect.fromCircle(center: const Offset(12.0, 10.5), radius: 1.45));
  bubble.addOval(Rect.fromCircle(center: const Offset(16.4, 10.5), radius: 1.45));

  canvas.drawPath(bubble, fill);
}

void _paintLocalImage(Canvas canvas, Color color) {
  // Rounded photo frame with mountain ridge and sun dot (cut out via evenOdd).
  final fill = Paint()
    ..color = color
    ..style = PaintingStyle.fill
    ..isAntiAlias = true;

  final path = Path()
    ..fillType = PathFillType.evenOdd
    ..addRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(2.2, 3.2, 19.6, 17.6),
        const Radius.circular(3.6),
      ),
    );

  // Sun cutout
  path.addOval(Rect.fromCircle(center: const Offset(8.0, 8.6), radius: 1.85));

  // Mountain silhouette cutout
  path
    ..moveTo(4.6, 18.0)
    ..lineTo(9.4, 12.6)
    ..lineTo(12.3, 15.6)
    ..lineTo(15.6, 11.2)
    ..lineTo(19.6, 18.0)
    ..close();

  canvas.drawPath(path, fill);
}

void _paintLocalPdf(Canvas canvas, Color color) {
  // Document page with dog-eared top-right corner and two text lines.
  final fill = Paint()
    ..color = color
    ..style = PaintingStyle.fill
    ..isAntiAlias = true;

  final doc = Path()
    ..fillType = PathFillType.evenOdd
    ..moveTo(6.2, 2.0)
    ..lineTo(14.0, 2.0)
    ..lineTo(20.0, 8.0)
    ..lineTo(20.0, 19.6)
    ..quadraticBezierTo(20.0, 22.0, 17.6, 22.0)
    ..lineTo(6.2, 22.0)
    ..quadraticBezierTo(3.8, 22.0, 3.8, 19.6)
    ..lineTo(3.8, 4.4)
    ..quadraticBezierTo(3.8, 2.0, 6.2, 2.0)
    ..close();

  // Corner fold crease cutout
  doc
    ..moveTo(13.8, 3.9)
    ..lineTo(18.1, 8.2)
    ..lineTo(14.8, 8.2)
    ..quadraticBezierTo(13.8, 8.2, 13.8, 7.2)
    ..close();

  // Text line cutouts
  doc.addRRect(
    RRect.fromRectAndRadius(
      const Rect.fromLTWH(7.2, 12.2, 9.4, 1.8),
      const Radius.circular(0.9),
    ),
  );
  doc.addRRect(
    RRect.fromRectAndRadius(
      const Rect.fromLTWH(7.2, 15.8, 6.6, 1.8),
      const Radius.circular(0.9),
    ),
  );

  canvas.drawPath(doc, fill);
}

void _paintLocalNote(Canvas canvas, Color color) {
  // Rounded note page with three clean text lines.
  final fill = Paint()
    ..color = color
    ..style = PaintingStyle.fill
    ..isAntiAlias = true;

  final note = Path()
    ..fillType = PathFillType.evenOdd
    ..addRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(3.4, 2.4, 17.2, 19.2),
        const Radius.circular(3.6),
      ),
    );

  note.addRRect(
    RRect.fromRectAndRadius(
      const Rect.fromLTWH(6.8, 7.2, 10.4, 1.8),
      const Radius.circular(0.9),
    ),
  );
  note.addRRect(
    RRect.fromRectAndRadius(
      const Rect.fromLTWH(6.8, 11.1, 10.4, 1.8),
      const Radius.circular(0.9),
    ),
  );
  note.addRRect(
    RRect.fromRectAndRadius(
      const Rect.fromLTWH(6.8, 15.0, 6.8, 1.8),
      const Radius.circular(0.9),
    ),
  );

  canvas.drawPath(note, fill);
}

// ---------------------------------------------------------------------------
// Minimal spec-compliant SVG `d` path parser (M/L/H/V/C/S/Q/T/A/Z)
// ---------------------------------------------------------------------------

/// Parses an SVG path data string (`d="..."`) into a Flutter [Path].
Path parseSvgPath(String d) {
  final path = Path();
  final scanner = _SvgPathScanner(d);

  var currentX = 0.0;
  var currentY = 0.0;
  var startX = 0.0;
  var startY = 0.0;
  var lastCubicControlX = 0.0;
  var lastCubicControlY = 0.0;
  var lastQuadControlX = 0.0;
  var lastQuadControlY = 0.0;
  var lastCommand = '';

  while (scanner.hasMore) {
    final cmd = scanner.readCommand() ?? lastCommand;
    if (cmd.isEmpty) break;

    switch (cmd) {
      case 'M':
      case 'm':
        final isRel = cmd == 'm';
        final x = scanner.readNumber();
        final y = scanner.readNumber();
        currentX = isRel ? currentX + x : x;
        currentY = isRel ? currentY + y : y;
        startX = currentX;
        startY = currentY;
        path.moveTo(currentX, currentY);
        lastCommand = isRel ? 'l' : 'L';
      case 'L':
      case 'l':
        final isRel = cmd == 'l';
        final x = scanner.readNumber();
        final y = scanner.readNumber();
        currentX = isRel ? currentX + x : x;
        currentY = isRel ? currentY + y : y;
        path.lineTo(currentX, currentY);
        lastCommand = cmd;
      case 'H':
      case 'h':
        final isRel = cmd == 'h';
        final x = scanner.readNumber();
        currentX = isRel ? currentX + x : x;
        path.lineTo(currentX, currentY);
        lastCommand = cmd;
      case 'V':
      case 'v':
        final isRel = cmd == 'v';
        final y = scanner.readNumber();
        currentY = isRel ? currentY + y : y;
        path.lineTo(currentX, currentY);
        lastCommand = cmd;
      case 'C':
      case 'c':
        final isRel = cmd == 'c';
        final x1 = scanner.readNumber() + (isRel ? currentX : 0);
        final y1 = scanner.readNumber() + (isRel ? currentY : 0);
        final x2 = scanner.readNumber() + (isRel ? currentX : 0);
        final y2 = scanner.readNumber() + (isRel ? currentY : 0);
        final x = scanner.readNumber() + (isRel ? currentX : 0);
        final y = scanner.readNumber() + (isRel ? currentY : 0);
        path.cubicTo(x1, y1, x2, y2, x, y);
        lastCubicControlX = x2;
        lastCubicControlY = y2;
        currentX = x;
        currentY = y;
        lastCommand = cmd;
      case 'S':
      case 's':
        final isRel = cmd == 's';
        final hasPrevCubic =
            lastCommand == 'C' ||
            lastCommand == 'c' ||
            lastCommand == 'S' ||
            lastCommand == 's';
        final x1 = hasPrevCubic ? 2 * currentX - lastCubicControlX : currentX;
        final y1 = hasPrevCubic ? 2 * currentY - lastCubicControlY : currentY;
        final x2 = scanner.readNumber() + (isRel ? currentX : 0);
        final y2 = scanner.readNumber() + (isRel ? currentY : 0);
        final x = scanner.readNumber() + (isRel ? currentX : 0);
        final y = scanner.readNumber() + (isRel ? currentY : 0);
        path.cubicTo(x1, y1, x2, y2, x, y);
        lastCubicControlX = x2;
        lastCubicControlY = y2;
        currentX = x;
        currentY = y;
        lastCommand = cmd;
      case 'Q':
      case 'q':
        final isRel = cmd == 'q';
        final x1 = scanner.readNumber() + (isRel ? currentX : 0);
        final y1 = scanner.readNumber() + (isRel ? currentY : 0);
        final x = scanner.readNumber() + (isRel ? currentX : 0);
        final y = scanner.readNumber() + (isRel ? currentY : 0);
        path.quadraticBezierTo(x1, y1, x, y);
        lastQuadControlX = x1;
        lastQuadControlY = y1;
        currentX = x;
        currentY = y;
        lastCommand = cmd;
      case 'T':
      case 't':
        final isRel = cmd == 't';
        final hasPrevQuad =
            lastCommand == 'Q' ||
            lastCommand == 'q' ||
            lastCommand == 'T' ||
            lastCommand == 't';
        final x1 = hasPrevQuad ? 2 * currentX - lastQuadControlX : currentX;
        final y1 = hasPrevQuad ? 2 * currentY - lastQuadControlY : currentY;
        final x = scanner.readNumber() + (isRel ? currentX : 0);
        final y = scanner.readNumber() + (isRel ? currentY : 0);
        path.quadraticBezierTo(x1, y1, x, y);
        lastQuadControlX = x1;
        lastQuadControlY = y1;
        currentX = x;
        currentY = y;
        lastCommand = cmd;
      case 'A':
      case 'a':
        final isRel = cmd == 'a';
        final rx = scanner.readNumber().abs();
        final ry = scanner.readNumber().abs();
        final rotation = scanner.readNumber();
        final largeArc = scanner.readFlag();
        final sweep = scanner.readFlag();
        final x = scanner.readNumber() + (isRel ? currentX : 0);
        final y = scanner.readNumber() + (isRel ? currentY : 0);
        if (rx == 0 || ry == 0) {
          path.lineTo(x, y);
        } else {
          path.arcToPoint(
            Offset(x, y),
            radius: Radius.elliptical(rx, ry),
            rotation: rotation,
            largeArc: largeArc,
            clockwise: sweep,
          );
        }
        currentX = x;
        currentY = y;
        lastCommand = cmd;
      case 'Z':
      case 'z':
        path.close();
        currentX = startX;
        currentY = startY;
        lastCommand = '';
      default:
        throw FormatException('Unsupported SVG path command: $cmd');
    }
  }

  return path;
}

class _SvgPathScanner {
  final String _src;
  int _pos = 0;

  _SvgPathScanner(this._src);

  bool get hasMore {
    _skipSeparators();
    return _pos < _src.length;
  }

  void _skipSeparators() {
    while (_pos < _src.length) {
      final c = _src.codeUnitAt(_pos);
      if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x2C) {
        _pos++;
      } else {
        break;
      }
    }
  }

  String? readCommand() {
    _skipSeparators();
    if (_pos >= _src.length) return null;
    final c = _src.codeUnitAt(_pos);
    final isLetter = (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);
    if (!isLetter) return null;
    _pos++;
    return String.fromCharCode(c);
  }

  bool readFlag() {
    _skipSeparators();
    if (_pos >= _src.length) {
      throw const FormatException('Unexpected end of SVG path reading flag');
    }
    final c = _src[_pos++];
    if (c == '0') return false;
    if (c == '1') return true;
    throw FormatException('Invalid SVG arc flag: $c');
  }

  double readNumber() {
    _skipSeparators();
    final start = _pos;
    if (_pos < _src.length && (_src[_pos] == '+' || _src[_pos] == '-')) {
      _pos++;
    }
    var hasDot = false;
    while (_pos < _src.length) {
      final c = _src.codeUnitAt(_pos);
      if (c >= 0x30 && c <= 0x39) {
        _pos++;
      } else if (c == 0x2E && !hasDot) {
        hasDot = true;
        _pos++;
      } else {
        break;
      }
    }
    if (_pos < _src.length && (_src[_pos] == 'e' || _src[_pos] == 'E')) {
      _pos++;
      if (_pos < _src.length && (_src[_pos] == '+' || _src[_pos] == '-')) {
        _pos++;
      }
      while (_pos < _src.length) {
        final c = _src.codeUnitAt(_pos);
        if (c >= 0x30 && c <= 0x39) {
          _pos++;
        } else {
          break;
        }
      }
    }
    if (_pos == start) {
      throw FormatException(
        'Expected number in SVG path at index $_pos: '
        '"${_src.substring(start, math.min(start + 12, _src.length))}"',
      );
    }
    return double.parse(_src.substring(start, _pos));
  }
}

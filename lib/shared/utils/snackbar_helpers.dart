import 'package:flutter/material.dart';

import '../widgets/glass_toast.dart';

/// Shows a Liquid Glass toast notification with a close button and 5s
/// auto-dismiss by default.
void showAppSnackBar(
  BuildContext context, {
  required String message,
  Duration duration = const Duration(seconds: 5),
  SnackBarAction? action,
  bool clearExisting = false,
  GlassToastType type = GlassToastType.plain,
  String? description,
}) {
  GlassToast.show(
    context,
    title: message,
    description: description,
    type: type,
    duration: duration,
    actionLabel: action?.label,
    onAction: action?.onPressed,
    clearExisting: clearExisting,
  );
}

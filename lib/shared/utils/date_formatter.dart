import 'package:intl/intl.dart';

String formatDate(DateTime date) {
  return DateFormat('yyyy-MM-dd').format(date);
}

String formatDateTime(DateTime date) {
  return DateFormat('yyyy-MM-dd HH:mm').format(date);
}

String formatRelative(DateTime date, {bool chinese = false}) {
  final now = DateTime.now();
  final diff = now.difference(date);

  // Guard against future timestamps (clock skew / timezone issues): treat them
  // as "just now" rather than producing a negative relative time.
  if (diff.inMinutes < 1) return chinese ? '刚刚' : 'just now';
  if (chinese) {
    if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
    if (diff.inDays < 1) return '${diff.inHours} 小时前';
    if (diff.inDays < 7) return '${diff.inDays} 天前';
    return formatDate(date);
  }
  if (diff.inHours < 1) return '${diff.inMinutes}m ago';
  if (diff.inDays < 1) return '${diff.inHours}h ago';
  if (diff.inDays < 7) return '${diff.inDays}d ago';

  return formatDate(date);
}

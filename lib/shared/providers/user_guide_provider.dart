import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/services/user_guide_store.dart';
import 'article_providers.dart';
import 'filter_providers.dart';

final userGuideVisibilityProvider = FutureProvider<bool>((ref) async {
  await ref.watch(hiveInitProvider.future);
  return UserGuideStore.isVisible();
});

final showUserGuideProvider = Provider<bool>((ref) {
  return ref.watch(userGuideVisibilityProvider).asData?.value == true &&
      ref.watch(unfilteredMemoryListProvider);
});

final dismissUserGuideProvider = Provider<Future<void> Function()>((ref) {
  return UserGuideStore.dismiss;
});

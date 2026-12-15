import '../models/chat_message_record.dart';
import '../models/chat_thread.dart';
import 'sync_mutation_service.dart';
import 'sync_outbox_service.dart';

/// Only portable history crosses devices. Run credentials, file paths,
/// tool events and retry context must never become executable on a peer.
class ChatSync {
  final SyncMutationService mutations;
  final String? Function() account;
  const ChatSync(this.mutations, this.account);

  static Map<String, dynamic> threadData(ChatThread thread) => {
    'schemaVersion': 1,
    'id': thread.id,
    'title': thread.title,
    'createdAt': thread.createdAt.toUtc().toIso8601String(),
    'updatedAt': thread.updatedAt.toUtc().toIso8601String(),
    'lastMessagePreview': thread.lastMessagePreview,
    'isPinned': thread.isPinned,
  };

  static Map<String, dynamic>? messageData(ChatMessageRecord message) {
    if (message.status != ChatMessageStatus.completed ||
        message.role == ChatMessageRole.system) {
      return null;
    }
    return {
      'schemaVersion': 1,
      'id': message.id,
      'threadId': message.threadId,
      'role': message.role.name,
      'createdAt': message.createdAt.toUtc().toIso8601String(),
      'content': message.content,
      'articleIds': message.articleIds,
      'weakArticleIds': message.weakArticleIds,
      'webUrls': message.webUrls,
      'method': message.method,
      'isNoResult': message.isNoResult,
      'feedback': message.feedback,
      'privateEvidenceUsed':
          message.privateEvidenceUsed ||
          message.attachments.isNotEmpty ||
          message.attachmentContext != null,
    };
  }

  static ChatThread readThread(Map<String, dynamic> data) => ChatThread(
    id: data['id'] as String,
    title: data['title'] as String,
    createdAt: DateTime.parse(data['createdAt'] as String),
    updatedAt: DateTime.parse(data['updatedAt'] as String),
    lastMessagePreview: data['lastMessagePreview'] as String,
    isPinned: data['isPinned'] as bool,
  );

  static ChatMessageRecord readMessage(
    Map<String, dynamic> data,
    ChatMessageRecord? local,
  ) {
    final role = ChatMessageRole.values.byName(data['role'] as String);
    final threadId = data['threadId'] as String;
    if (role == ChatMessageRole.system ||
        threadId.isEmpty ||
        (local != null && (local.threadId != threadId || local.role != role))) {
      throw const FormatException('Invalid chat message identity');
    }
    final content = data['content'] as String;
    final unchanged = local?.content == content;
    final base = unchanged
        ? local!
        : ChatMessageRecord(
            id: data['id'] as String,
            threadId: threadId,
            role: role,
            content: content,
            createdAt: DateTime.parse(data['createdAt'] as String),
            attachments: local?.attachments ?? const [],
            attachmentIdsForCleanup: local?.attachmentIdsForCleanup ?? const [],
          );
    return base.copyWith(
      articleIds: List<String>.from(data['articleIds'] as List),
      weakArticleIds: List<String>.from(data['weakArticleIds'] as List),
      webUrls: List<String>.from(data['webUrls'] as List),
      method: data['method'] as String?,
      isNoResult: data['isNoResult'] as bool,
      feedback: data['feedback'] as int?,
      privateEvidenceUsed:
          base.privateEvidenceUsed || data['privateEvidenceUsed'] == true,
      status: ChatMessageStatus.completed,
    );
  }

  Future<void> thread(ChatThread thread) => mutations.upsert(
    accountId: account(),
    collection: SyncCollections.chatThreads,
    itemId: thread.id,
    payload: threadData(thread),
  );

  Future<void> message(ChatMessageRecord message) async {
    final data = messageData(message);
    if (data == null) return;
    final owner = message.aiRunOwnerUserId ?? account();
    await mutations.upsert(
      accountId: owner,
      collection: SyncCollections.chatMessages,
      itemId: message.id,
      payload: data,
    );
  }

  Future<void> deleteMessage(String id) => mutations.delete(
    accountId: account(),
    collection: SyncCollections.chatMessages,
    itemId: id,
  );

  Future<void> deleteThread(
    String id,
    Iterable<ChatMessageRecord> messages,
  ) async {
    final owner = account();
    await mutations.delete(
      accountId: owner,
      collection: SyncCollections.chatThreads,
      itemId: id,
    );
    for (final message in messages) {
      if (messageData(message) != null) {
        await mutations.delete(
          accountId: owner,
          collection: SyncCollections.chatMessages,
          itemId: message.id,
        );
      }
    }
  }
}

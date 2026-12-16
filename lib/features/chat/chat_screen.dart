import 'dart:async';
import '../../shared/providers/pipeline_provider.dart';
import 'dart:developer' as developer;
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show BoxHitTestResult, RenderStack;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';
import '../../config/routes.dart';
import '../../data/models/chat_attachment.dart';
import '../../data/models/chat_message_record.dart';
import '../../data/models/passage.dart';
import '../../data/models/source_platform.dart';
import '../../data/services/account_vault.dart';
import '../../data/services/agent_client_tool_store.dart';
import '../../data/services/chat_attachment_pipeline.dart';
import '../../data/services/chat_attachment_service.dart';
import '../../data/services/device_embedding_service.dart';
import '../../data/services/hosted_agent_service.dart';
import '../../data/services/hosted_ai_capabilities.dart';
import '../../data/services/hosted_task_run_service.dart';
import '../../data/services/personal_context.dart';
import '../../data/services/memory_sync_state.dart';
import '../../data/services/sync_protocol.dart';
import '../../shared/providers/connectivity_provider.dart';
import '../../data/services/long_term_memory.dart';
import '../../data/services/memory_evaluator.dart';
import '../../data/services/recall_policy.dart';
import '../../data/services/recall_selector.dart';
import '../../data/services/rag_citation.dart';
import '../../data/services/rag_conversation_service.dart';
import '../../data/services/retrieval_service.dart';
import '../../shared/providers/chat_providers.dart';
import '../../shared/providers/attachment_providers.dart';
import '../../shared/providers/auth_provider.dart';
import '../../shared/providers/locale_provider.dart';
import '../../shared/providers/passage_providers.dart';
import '../../shared/providers/recall_preferences_provider.dart';
import '../../shared/providers/sync_providers.dart';
import '../../shared/providers/settings_providers.dart';
import '../../shared/utils/ai_error_messages.dart';
import '../../shared/utils/locale_strings.dart';
import '../../shared/utils/snackbar_helpers.dart';
import '../../shared/widgets/agent_client_tool_host.dart';
import '../../shared/widgets/glass_backdrop.dart';
import '../../shared/widgets/glass_menu.dart';
import '../../shared/widgets/glass_surface.dart';
import 'chat_message.dart';
import 'chat_bubble.dart';
import 'chat_empty_state.dart';
import 'chat_history_drawer.dart';
import 'chat_input_bar.dart';
import 'chat_settings_sheet.dart';
import 'chat_skills_sheet.dart';
import '../../shared/utils/skill_mentions.dart';
import 'chat_tool_log.dart';
import 'chat_tools_sheet.dart';
import 'note_review_card.dart';
import '../../data/services/note_editor.dart';

enum _ChatToolAction { image, file, skill }

typedef _PreparedRecall = ({
  RecallScope? scope,
  ChatRecall? record,
  HostedPersonalContext? request,
});

/// Builds only complete user/assistant history pairs for hosted chat.
///
/// Attachment contents are intentionally excluded. Their private provenance
/// is represented by a pair-equal flag that becomes sticky after first use.
List<RagConversationTurn> buildCompletedChatHistory(
  List<ChatMessageRecord> messages, {
  RecallScope? scope,
  List<String> sources = const [],
  int memoryBarrier = 0,
  Set<String> hiddenHistory = const {},
}) {
  final turns = <RagConversationTurn>[];
  ChatMessageRecord? pendingUser;
  var stickyPrivateEvidence = false;
  for (final message in messages) {
    if (message.status != ChatMessageStatus.completed ||
        message.role == ChatMessageRole.system ||
        message.content.trim().isEmpty) {
      continue;
    }
    if (message.role == ChatMessageRole.user) {
      pendingUser = message;
      continue;
    }
    final user = pendingUser;
    if (message.role != ChatMessageRole.assistant || user == null) continue;
    pendingUser = null;
    // A previous memory receipt is not evidence for a later question.
    if (hiddenHistory.contains(user.id) ||
        hiddenHistory.contains(message.id) ||
        (message.errorCode == 'memory_not_saved') ||
        LongTermMemory.usedBy(message) ||
        (memoryBarrier > 0 &&
            user.createdAt.millisecondsSinceEpoch <= memoryBarrier)) {
      continue;
    }
    final recall = message.recall;
    if (recall != null &&
        recall.sources.isNotEmpty &&
        (message.feedback == -1 ||
            AgentClientToolStore.citedNumbers(message.content).length !=
                message.articleIds.length)) {
      // An unresolved citation may refer to a deleted revision.
      continue;
    }
    // Never launder a past private answer into a less restricted request.
    // The underlying evidence must be independently selected again.
    if (user.threadId != message.threadId ||
        (scope != null && !scope.includes(message)) ||
        (recall != null &&
            (scope == null ||
                !recall.sources.every(sources.contains) ||
                (recall.questionId != null && recall.questionId != user.id)))) {
      continue;
    }
    stickyPrivateEvidence =
        stickyPrivateEvidence ||
        _chatMessageUsedPrivateEvidence(user) ||
        _chatMessageUsedPrivateEvidence(message);
    turns.add(
      RagConversationTurn(
        role: 'user',
        content: user.content.trim(),
        privateEvidence: stickyPrivateEvidence,
      ),
    );
    turns.add(
      RagConversationTurn(
        role: 'assistant',
        content: message.content.trim(),
        privateEvidence: stickyPrivateEvidence,
      ),
    );
  }
  return List.unmodifiable(turns);
}

/// A saved answer can outlive the article it cited. Do not send an old
/// citation to a new revision just because both use the same local ID.
ChatMessage chatMessageForDisplay(
  ChatMessageRecord record,
  Map<String, Article> articles,
) {
  final recall = record.recall;
  if (recall != null &&
      recall.sources.isNotEmpty &&
      record.articleIds.isNotEmpty) {
    final current = record.articleIds
        .where((id) {
          final article = articles[id];
          return article != null &&
              article.hasPublishedMemory &&
              recall.sources.contains(articleRevision(article));
        })
        .toList(growable: false);
    if (current.length != record.articleIds.length) {
      record = record.copyWith(articleIds: current);
    }
  }
  return ChatMessage.fromRecord(record);
}

bool _chatMessageUsedPrivateEvidence(ChatMessageRecord message) {
  final method = message.method?.trim().toLowerCase();
  final localMethod = method?.endsWith('+web') == true
      ? method!.substring(0, method.length - '+web'.length)
      : method;
  final hasLegacyLocalMethod =
      localMethod == RetrievalMethod.vector.name ||
      localMethod == RetrievalMethod.keyword.name ||
      localMethod == RetrievalMethod.hybrid.name ||
      localMethod == 'local' ||
      localMethod == 'attachment';
  return message.privateEvidenceUsed ||
      message.articleIds.isNotEmpty ||
      hasLegacyLocalMethod ||
      message.attachments.isNotEmpty ||
      message.attachmentIdsForCleanup.isNotEmpty ||
      message.attachmentContext?.trim().isNotEmpty == true ||
      message.content.contains(legacyPrivateAttachmentMarker);
}

/// Keeps private-source DLP attached to the current question even when retry
/// construction removes that question/answer pair from conversational history.
bool chatRequestHasPrivateEvidence({
  required ChatMessageRecord currentUser,
  required List<RagConversationTurn> history,
}) {
  return _chatMessageUsedPrivateEvidence(currentUser) ||
      history.any((turn) => turn.privateEvidence);
}

/// Preserves a durable DLP anchor even when a crash left its assistant
/// incomplete, so the source message cannot be represented in wire history.
bool chatThreadHasPrivateEvidence(Iterable<ChatMessageRecord> messages) {
  return messages.any(_chatMessageUsedPrivateEvidence);
}

/// Repairs older pair records where only the assistant carried provenance.
///
/// Retry replaces the assistant in place and removes the pair from prompt
/// history, so the source user must become the durable provenance anchor before
/// the old assistant flag is cleared.
ChatMessageRecord repairRetrySourceUserProvenance({
  required ChatMessageRecord sourceUser,
  required ChatMessageRecord previousAssistant,
  required List<RagConversationTurn> history,
}) {
  final privateEvidence =
      _chatMessageUsedPrivateEvidence(sourceUser) ||
      _chatMessageUsedPrivateEvidence(previousAssistant) ||
      history.any((turn) => turn.privateEvidence);
  return privateEvidence && !sourceUser.privateEvidenceUsed
      ? sourceUser.copyWith(privateEvidenceUsed: true)
      : sourceUser;
}

class _AnswerRunControl {
  final int localRunId;
  String? threadId;
  String? messageId;
  String? requestKey;
  String? serverRunId;
  bool cancelRequested = false;
  bool agentRequestStarted = false;
  bool durableRunExpected = false;
  String? editorOwner;
  String? recallEpoch;
  HostedAgentService? observer;
  bool wantsWeb = false;
  int? blankRevision;

  _AnswerRunControl(this.localRunId);
}

class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({super.key});

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen>
    with WidgetsBindingObserver {
  final _controller = TextEditingController();
  String? get _ownerKey {
    final session = ref.read(currentSessionProvider);
    return session == null
        ? null
        : '${session.user.id}\u0000${session.device.id}';
  }

  final _inputFocusNode = FocusNode(debugLabel: 'chat-input');
  final _toolsParkingFocusNode = FocusNode(
    debugLabel: 'chat-tools-parking',
    skipTraversal: true,
  );
  final _scrollController = ScrollController();
  int _blankRevision = 0;
  final _savedDrafts =
      <String, (TextEditingValue, List<ChatAttachmentDraft>, bool)>{};

  _AnswerRunControl? get _visibleRun {
    final threadId = ref.read(chatSessionsProvider).valueOrNull?.activeThreadId;
    for (final control in _answerRunControls.values) {
      if (!control.cancelRequested &&
          control.threadId == threadId &&
          (threadId != null || control.blankRevision == _blankRevision)) {
        return control;
      }
    }
    return null;
  }

  ChatMessageRecord? get _pendingServerMessage {
    final state = ref.read(chatSessionsProvider).valueOrNull;
    if (state == null) return null;
    for (final message in state.messages.reversed) {
      if (message.status == ChatMessageStatus.sending &&
          message.aiRunId != null &&
          message.errorCode != 'hosted_cancel_requested') {
        return message;
      }
    }
    return null;
  }

  bool get _loading => _visibleRun != null || _pendingServerMessage != null;
  bool _keyboardWasOpen = false;
  String? _historyTransitionThreadId;
  final List<ChatAttachmentDraft> _attachmentDrafts = [];
  bool _pickingAttachments = false;
  String? _selectedUserMessageId;
  ChatMessageRecord? _editingMessage;
  (TextEditingValue, List<ChatAttachmentDraft>)? _preEditDraft;
  HostedAgentSkillCatalog? _cachedSkillCatalog;
  HostedAgentService? _cachedSkillCatalogService;

  /// Whether the jump-to-bottom button should be visible: true when the
  /// list has content below the viewport, false when already at the bottom.
  bool _showJumpToBottom = false;

  /// Local IDs identify individual attempts across all open conversations.
  int _answerRunId = 0;
  final Map<int, _AnswerRunControl> _answerRunControls = {};

  /// Coalesce recovery scans. Each stream owns its own observer.
  static const int _maxPendingServerRunResumeRetries = 3;
  bool _resumingServerRuns = false;
  bool _pendingServerRunResumeRequested = false;
  int _pendingServerRunResumeFailures = 0;
  Timer? _pendingServerRunResumeRetryTimer;
  final Set<String> _liveServerRunIds = <String>{};
  Future<void>? _hostedCapabilitiesRefresh;
  final _historyKey = GlobalKey<DrawerControllerState>();
  final GlobalKey _toolsAnchorKey = GlobalKey();
  final GlobalKey _settingsAnchorKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _schedulePendingServerRunResume();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pendingServerRunResumeRetryTimer?.cancel();
    final unsent = [
      ..._attachmentDrafts,
      if (_preEditDraft != null) ..._preEditDraft!.$2,
      for (final draft in _savedDrafts.values) ...draft.$2,
    ];
    if (unsent.isNotEmpty) {
      unawaited(ref.read(chatAttachmentServiceProvider).discardDrafts(unsent));
    }
    _controller.dispose();
    _inputFocusNode.dispose();
    _toolsParkingFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _pickImageAttachments() {
    return _pickAttachments(images: true);
  }

  Future<void> _pickFileAttachments() {
    return _pickAttachments(images: false);
  }

  Future<void> _pickAttachments({required bool images}) async {
    if (_pickingAttachments) return;
    _pickingAttachments = true;
    try {
      await _pickAttachmentsOnce(images: images);
    } finally {
      _pickingAttachments = false;
    }
  }

  Future<void> _pickAttachmentsOnce({required bool images}) async {
    final pickedFor = ref
        .read(chatSessionsProvider)
        .valueOrNull
        ?.activeThreadId;
    final revision = _blankRevision;
    if (images &&
        !ref.read(chatModelSupportsImageInputProvider) &&
        ref.read(hostedAiEnabledProvider)) {
      await _refreshHostedCapabilities(forceNetwork: true);
      if (!mounted) return;
    }
    final service = ref.read(chatAttachmentServiceProvider);
    final hostedAgent = ref.read(hostedAgentServiceProvider);
    final usesHostedAgent = hostedAgent != null;
    final agentImageCapabilities = images && usesHostedAgent
        ? ref.read(hostedAgentImageInputCapabilitiesProvider)
        : null;
    final existingEditAttachments =
        _editingMessage?.attachments ?? const <ChatAttachment>[];
    final currentAttachments = [
      ...existingEditAttachments,
      ..._attachmentDrafts.map((draft) => draft.attachment),
    ];
    final globalRemainingSlots = maxChatAttachments - currentAttachments.length;
    final usedImageSlots = currentAttachments
        .where((attachment) => attachment.isImage)
        .length;
    final imageSlotLimit = agentImageCapabilities == null
        ? maxChatAttachments
        : math.min(agentImageCapabilities.maxImages, maxHostedAgentImages);
    final remainingSlots = images
        ? math.min(globalRemainingSlots, imageSlotLimit - usedImageSlots)
        : globalRemainingSlots;
    final usedBytes = currentAttachments.fold<int>(
      0,
      (total, attachment) => total + attachment.byteLength,
    );
    final usedImageBytes = currentAttachments
        .where((attachment) => attachment.isImage)
        .fold<int>(0, (total, attachment) => total + attachment.byteLength);
    final globalRemainingBytes = maxChatAttachmentTotalBytes - usedBytes;
    final imageByteLimit = agentImageCapabilities == null
        ? maxChatAttachmentTotalBytes
        : math.min(
            agentImageCapabilities.maxTotalImageBytes,
            maxHostedAgentImageTotalBytes,
          );
    final remainingImageBytes = math.min(
      globalRemainingBytes,
      imageByteLimit - usedImageBytes,
    );
    if (remainingSlots <= 0) {
      showAppSnackBar(
        context,
        message: images && usesHostedAgent
            ? ref.read(stringsProvider).chatAgentImageTooMany
            : ref.read(stringsProvider).chatAttachmentTooMany,
      );
      return;
    }
    if ((images ? remainingImageBytes : globalRemainingBytes) <= 0) {
      showAppSnackBar(
        context,
        message: usesHostedAgent
            ? ref.read(stringsProvider).chatAgentImageTooLarge
            : ref.read(stringsProvider).chatAttachmentTooLarge,
      );
      return;
    }
    final allowedImages = agentImageCapabilities == null
        ? chatImageExtensions
        : chatImageExtensionsForMimeTypes(
            agentImageCapabilities.mimeTypes.intersection(
              hostedAgentImageMimeTypes,
            ),
          );
    if (images && allowedImages.isEmpty) {
      showAppSnackBar(
        context,
        message: ref.read(stringsProvider).chatAttachmentUnsupported,
      );
      return;
    }
    try {
      final picked = images
          ? await service.pickImages(
              extensions: allowedImages,
              remainingSlots: remainingSlots,
              remainingBytes: remainingImageBytes,
              maxFileBytes: agentImageCapabilities == null
                  ? maxChatAttachmentBytes
                  : math.min(
                      agentImageCapabilities.maxImageBytes,
                      maxHostedAgentImageBytes,
                    ),
            )
          : await service.pickFiles(
              extensions: chatFileExtensions.difference(
                {
                  'docx',
                  'xlsx',
                }.difference(hostedAgent?.officeFileExtensions ?? const {}),
              ),
              remainingSlots: remainingSlots,
              remainingBytes: globalRemainingBytes,
            );
      if (!mounted ||
          pickedFor !=
              ref.read(chatSessionsProvider).valueOrNull?.activeThreadId ||
          (pickedFor == null && revision != _blankRevision)) {
        await service.discardDrafts(picked);
        return;
      }
      if (picked.isNotEmpty) {
        try {
          if (hostedAgent != null) {
            _validateHostedFiles(hostedAgent, [
              ..._attachmentDrafts,
              ...picked,
            ]);
          }
        } catch (_) {
          await service.discardDrafts(picked);
          rethrow;
        }
        setState(() => _attachmentDrafts.addAll(picked));
      }
    } catch (error) {
      if (!mounted) return;
      showAppSnackBar(
        context,
        message: _localizedAttachmentError(
          ref.read(stringsProvider),
          error,
          hostedImages: images && usesHostedAgent,
        ),
      );
    }
  }

  void _validateHostedFiles(
    HostedAgentService agent,
    List<ChatAttachmentDraft> drafts,
  ) {
    _validateHostedAttachments(agent, [
      ...?_editingMessage?.attachments,
      ...drafts.map((draft) => draft.attachment),
    ]);
  }

  void _validateHostedAttachments(
    HostedAgentService agent,
    Iterable<ChatAttachment> attachments,
  ) {
    var textCount = 0;
    var officeCount = 0;
    var officeBytes = 0;
    for (final file in attachments) {
      if (file.isImage) continue;
      final extension = file.officeExtension;
      if (extension != null &&
          !file.isPdf &&
          !agent.officeFileExtensions.contains(extension)) {
        throw ChatAttachmentException(
          'chat_model_no_office_input',
          fileName: file.originalFileName,
        );
      }
      if (!agent.officeFileExtensions.contains(extension)) {
        textCount++;
        continue;
      }
      officeCount++;
      if (file.byteLength > agent.maxFileBytes) {
        throw ChatAttachmentException(
          'hosted_file_limit',
          fileName: file.originalFileName,
        );
      }
      officeBytes += file.byteLength;
    }
    if (textCount > agent.maxAttachments ||
        officeCount > agent.maxFiles ||
        officeBytes > agent.maxTotalFileBytes) {
      throw const ChatAttachmentException('hosted_file_limit');
    }
  }

  void _removeAttachment(ChatAttachmentDraft draft) {
    setState(() => _attachmentDrafts.remove(draft));
    unawaited(
      ref
          .read(chatAttachmentServiceProvider)
          .discardDraft(draft)
          .catchError((_) {}),
    );
  }

  @override
  void didChangeMetrics() {
    // When the keyboard collapses (e.g. system back button) the input field
    // would otherwise keep focus forever — dismiss it explicitly.
    if (!mounted) return;
    final viewInsets = View.of(context).viewInsets.bottom;
    if (viewInsets == 0 && _keyboardWasOpen) {
      FocusManager.instance.primaryFocus?.unfocus();
    }
    _keyboardWasOpen = viewInsets > 0;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Reconnect to a durable hosted run after the OS has paused the app or
      // the network connection has been recreated. The server task itself is
      // independent of this lifecycle callback.
      _schedulePendingServerRunResume();
      if (ref.read(hostedAiEnabledProvider) &&
          ref.read(hostedAgentServiceProvider) == null) {
        unawaited(_refreshHostedCapabilities(forceNetwork: true));
      }
    }
  }

  Future<void> _refreshHostedCapabilities({bool forceNetwork = false}) {
    final active = _hostedCapabilitiesRefresh;
    if (active != null) return active;

    late final Future<void> refresh;
    refresh = _runHostedCapabilitiesRefresh(forceNetwork: forceNetwork)
        .whenComplete(() {
          if (identical(_hostedCapabilitiesRefresh, refresh)) {
            _hostedCapabilitiesRefresh = null;
          }
        });
    _hostedCapabilitiesRefresh = refresh;
    return refresh;
  }

  Future<void> _runHostedCapabilitiesRefresh({
    required bool forceNetwork,
  }) async {
    if (!mounted || !ref.read(hostedAiEnabledProvider)) return;
    if (forceNetwork) HostedAiCapabilitiesCache.instance.clear();
    ref.invalidate(hostedAiCapabilitiesProvider);
    try {
      await ref.read(hostedAiCapabilitiesProvider.future);
    } catch (_) {
      // The provider schedules its own retry. Callers use the nullable Agent
      // service as the fail-closed availability result.
    }
  }

  void _toggleUserMessageActions(String messageId) {
    setState(() {
      _selectedUserMessageId = _selectedUserMessageId == messageId
          ? null
          : messageId;
    });
  }

  void _clearSelectedUserMessage() {
    if (_selectedUserMessageId == null) return;
    setState(() => _selectedUserMessageId = null);
  }

  Future<void> _copyUserMessage(ChatMessageRecord record) async {
    final text = record.content;
    if (text.trim().isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    setState(() => _selectedUserMessageId = null);
    final s = ref.read(stringsProvider);
    showAppSnackBar(context, message: s.isChinese ? '已复制' : 'Copied');
  }

  bool _hasActiveTrailingRun(
    List<ChatMessageRecord> messages,
    String messageId,
  ) {
    final index = messages.indexWhere((m) => m.id == messageId);
    if (index == -1) return false;
    for (var i = index + 1; i < messages.length; i++) {
      final trailing = messages[i];
      if (trailing.status == ChatMessageStatus.sending ||
          trailing.hasUnresolvedAiRunCreate ||
          trailing.errorCode == 'hosted_cancel_requested') {
        return true;
      }
    }
    return false;
  }

  bool _mayResend(Iterable<ChatMessageRecord> records) {
    final session = ref.read(currentSessionProvider);
    for (final message in records) {
      if ((message.aiRunOwnerUserId != null &&
              message.aiRunOwnerUserId != session?.user.id) ||
          (message.aiRunOwnerDeviceId != null &&
              message.aiRunOwnerDeviceId != session?.device.id)) {
        showAppSnackBar(
          context,
          message: ref.read(stringsProvider).isChinese
              ? '请在原账号和设备上编辑或重试。'
              : 'Edit or retry on the original account and device.',
        );
        return false;
      }
    }
    return true;
  }

  void _startEditingUserMessage(ChatMessageRecord record) {
    if (_loading || _pickingAttachments) return;
    final chatState = ref.read(chatSessionsProvider).valueOrNull;
    if (chatState == null || chatState.activeThreadId != record.threadId) {
      return;
    }
    if (_hasActiveTrailingRun(chatState.messages, record.id)) {
      final s = ref.read(stringsProvider);
      showAppSnackBar(
        context,
        message: s.isChinese
            ? '当前对话仍有进行中的回复，请稍后再编辑。'
            : 'Wait for the active reply to finish before editing.',
      );
      return;
    }

    final List<ChatAttachmentDraft> draftsToDiscard;
    if (_editingMessage == null) {
      _preEditDraft = (_controller.value, List.of(_attachmentDrafts));
      draftsToDiscard = const [];
    } else if (_editingMessage!.id == record.id) {
      setState(() => _selectedUserMessageId = null);
      _inputFocusNode.requestFocus();
      return;
    } else {
      draftsToDiscard = List.of(_attachmentDrafts);
    }

    setState(() {
      _selectedUserMessageId = null;
      _editingMessage = record;
      _attachmentDrafts.clear();
    });
    if (draftsToDiscard.isNotEmpty) {
      unawaited(
        ref.read(chatAttachmentServiceProvider).discardDrafts(draftsToDiscard),
      );
    }
    _controller.value = TextEditingValue(
      text: record.content,
      selection: TextSelection.collapsed(offset: record.content.length),
    );
    _inputFocusNode.requestFocus();
  }

  void _cancelEditingUserMessage({bool restoreComposer = true}) {
    if (_editingMessage == null) return;
    final discarded = List.of(_attachmentDrafts);
    final preEdit = _preEditDraft;
    setState(() {
      _editingMessage = null;
      _preEditDraft = null;
      _attachmentDrafts.clear();
      if (restoreComposer && preEdit != null) {
        _attachmentDrafts.addAll(preEdit.$2);
      }
    });
    if (restoreComposer) {
      _controller.value = preEdit?.$1 ?? TextEditingValue.empty;
    } else if (preEdit != null && preEdit.$2.isNotEmpty) {
      unawaited(
        ref.read(chatAttachmentServiceProvider).discardDrafts(preEdit.$2),
      );
    }
    if (discarded.isNotEmpty) {
      unawaited(
        ref.read(chatAttachmentServiceProvider).discardDrafts(discarded),
      );
    }
  }

  Future<void> _submitEditedMessage() async {
    final editing = _editingMessage;
    if (editing == null || _loading || _pickingAttachments) return;
    final typedQuery = _controller.text.trim();
    final addedDrafts = List<ChatAttachmentDraft>.of(_attachmentDrafts);
    final mergedAttachments = <ChatAttachment>[
      ...editing.attachments,
      ...addedDrafts.map((draft) => draft.attachment),
    ];
    if (typedQuery.isEmpty && mergedAttachments.isEmpty) return;

    // If nothing changed, exit edit mode without truncating later turns.
    if (typedQuery == editing.content.trim() && addedDrafts.isEmpty) {
      _dismissInputFocus();
      _cancelEditingUserMessage();
      return;
    }

    final s = ref.read(stringsProvider);
    final query = typedQuery.isEmpty
        ? s.chatAttachmentDefaultPrompt
        : typedQuery;

    final hostedAgent = ref.read(hostedAgentServiceProvider);
    final hostedImages =
        hostedAgent != null && mergedAttachments.any((att) => att.isImage);
    if (hostedAgent != null) {
      try {
        _validateHostedAttachments(hostedAgent, mergedAttachments);
      } catch (error) {
        showAppSnackBar(context, message: _localizedAttachmentError(s, error));
        return;
      }
    }
    if (hostedImages) {
      final capabilities = ref.read(hostedAgentImageInputCapabilitiesProvider);
      try {
        if (capabilities == null) {
          throw const ChatAttachmentException('chat_model_no_image_input');
        }
        validateNativeImageAttachmentEnvelope(
          mergedAttachments,
          maxImages: math.min(capabilities.maxImages, maxHostedAgentImages),
          maxImageBytes: math.min(
            capabilities.maxImageBytes,
            maxHostedAgentImageBytes,
          ),
          maxTotalImageBytes: math.min(
            capabilities.maxTotalImageBytes,
            maxHostedAgentImageTotalBytes,
          ),
          allowedMimeTypes: capabilities.mimeTypes.intersection(
            hostedAgentImageMimeTypes,
          ),
        );
      } catch (error) {
        showAppSnackBar(
          context,
          message: _localizedAttachmentError(s, error, hostedImages: true),
        );
        return;
      }
    }

    final chatState = ref.read(chatSessionsProvider).valueOrNull;
    if (chatState == null || chatState.activeThreadId != editing.threadId) {
      _cancelEditingUserMessage();
      return;
    }
    if (!_mayResend(chatState.messages.skipWhile((m) => m.id != editing.id))) {
      return;
    }

    _dismissInputFocus();

    final savedPreEdit = _preEditDraft;
    final runId = ++_answerRunId;
    final requestKey = const Uuid().v4();
    final runControl = _AnswerRunControl(runId)
      ..threadId = editing.threadId
      ..recallEpoch = ref.read(recallPreferencesProvider)?.epoch
      ..blankRevision = _blankRevision
      ..wantsWeb = ref.read(chatWebSearchEnabledProvider)
      ..requestKey = requestKey
      ..editorOwner = _ownerKey;
    setState(() {
      _selectedUserMessageId = null;
      _editingMessage = null;
      _preEditDraft = null;
      _answerRunControls[runId] = runControl;
      _attachmentDrafts.removeWhere(addedDrafts.contains);
      _controller.clear();
    });

    final sessions = ref.read(chatSessionsProvider.notifier);
    ChatMessageRecord? pending;
    EditUserMessageResult? editResult;
    try {
      editResult = await sessions.editUserMessageAndTruncate(
        threadId: editing.threadId,
        messageId: editing.id,
        newContent: query,
        addedAttachments: addedDrafts
            .map((draft) => draft.attachment)
            .toList(growable: false),
      );
      if (editResult == null) {
        if (mounted && identical(_visibleRun, runControl)) {
          setState(() {
            _editingMessage = editing;
            _preEditDraft = savedPreEdit;
            _attachmentDrafts.insertAll(0, addedDrafts);
            _controller.value = TextEditingValue(
              text: typedQuery,
              selection: TextSelection.collapsed(offset: typedQuery.length),
            );
          });
          showAppSnackBar(
            context,
            message: s.isChinese
                ? '当前无法编辑该消息，请稍后重试。'
                : 'Could not edit this message right now.',
          );
        } else {
          await ref
              .read(chatAttachmentServiceProvider)
              .discardDrafts(addedDrafts);
          if (savedPreEdit != null && savedPreEdit.$2.isNotEmpty) {
            await ref
                .read(chatAttachmentServiceProvider)
                .discardDrafts(savedPreEdit.$2);
          }
        }
        return;
      }

      if (savedPreEdit != null && savedPreEdit.$2.isNotEmpty) {
        unawaited(
          ref
              .read(chatAttachmentServiceProvider)
              .discardDrafts(savedPreEdit.$2),
        );
      }

      for (final removed in editResult.removedMessages) {
        final removedRunId = removed.aiRunId;
        if (removedRunId != null) {
          unawaited(
            ref.read(agentClientToolLifecycleProvider).revokeRun(removedRunId),
          );
        }
      }

      final threadPrivateEvidenceContext = chatThreadHasPrivateEvidence(
        editResult.priorMessages,
      );

      sessions.beginRequest(requestKey);
      pending = await sessions.addPendingMessage(
        requestKey: requestKey,
        threadId: editResult.threadId,
        query: query,
      );
      runControl
        ..messageId = pending.id
        ..requestKey = pending.aiRunRequestKey;
      if (runControl.cancelRequested) {
        await _finishUnstartedCancellation(runControl, sessions);
        return;
      }
      await _runAnswer(
        pending: pending,
        userMessage: editResult.userMessage,
        previousRunId: _previousRun(editResult.priorMessages),
        previousMessages: editResult.priorMessages,
        threadPrivateEvidenceContext: threadPrivateEvidenceContext,
        runControl: runControl,
      );
    } catch (error, stackTrace) {
      if (editResult == null && mounted) {
        if (identical(_visibleRun, runControl)) {
          setState(() {
            _editingMessage = editing;
            _preEditDraft = savedPreEdit;
            _attachmentDrafts.insertAll(0, addedDrafts);
            if (_controller.text.isEmpty) {
              _controller.text = typedQuery;
            }
          });
        } else {
          await ref
              .read(chatAttachmentServiceProvider)
              .discardDrafts(addedDrafts);
        }
      }
      _handleRunFailure(
        pending: pending,
        error: error,
        stackTrace: stackTrace,
        runId: runId,
      );
    } finally {
      sessions.endRequest(requestKey);
      _finishLoading(runId);
    }
  }

  // A signed-in session alone is not permission to move an unsynced
  // library to a hosted agent. Keep the device route until v3 bootstrap.
  bool get _cloudCandidate =>
      ref
              .read(hostedAgentClientToolsCapabilitiesProvider)
              ?.cloudAgentAvailable ==
          true &&
      ref.read(connectivityProvider).valueOrNull != false;

  Future<bool> _cloudReady() async {
    if (!_cloudCandidate) return false;
    final session = ref.read(currentSessionProvider);
    if (session == null || session.user.id != session.device.userId) {
      return false;
    }
    final account = session.user.id;
    final vault = AccountVault.current;
    final state = ref.read(syncStateProvider);
    try {
      await state.loadVaultAccess();
      if (!state.permitsVaultAccess(account, automatic: true) ||
          !await state.isInitialized(
            account,
            protocolVersion: SyncProtocol.protocolVersion,
          ) ||
          !await state.chatInitialized(account) ||
          await MemorySyncState.count(vault, account) > 0) {
        return false;
      }
      return mounted &&
          identical(vault, AccountVault.current) &&
          _cloudCandidate &&
          ref.read(currentSessionProvider)?.user.id == account &&
          ref.read(currentSessionProvider)?.device.id == session.device.id;
    } catch (_) {
      return false;
    }
  }

  Future<void> _send([String? overrideQuery]) async {
    final pause = LongTermMemory.pauseCommand(_controller.text);
    if (overrideQuery == null &&
        !_loading &&
        !_pickingAttachments &&
        !LongTermMemory.handlesWithdrawal(_controller.text) &&
        (pause != null || requestsRecallReset(_controller.text)) &&
        !await _cloudReady()) {
      if (!mounted) return;
      final s = ref.read(stringsProvider);
      try {
        final owner = _ownerKey;
        if (pause != null && owner != null) {
          final id = ref.read(currentSessionProvider)!.user.id;
          final memory = await LongTermMemory.open(id);
          if (!mounted || _ownerKey != owner) return;
          await memory.setPaused(pause);
        }
        if (!mounted || _ownerKey != owner) return;
        if (pause != false) {
          await ref.read(recallPreferencesProvider.notifier).resetHistory();
        }
        if (!mounted) return;
        if (_editingMessage != null) {
          _cancelEditingUserMessage();
        } else {
          _controller.clear();
        }
        showAppSnackBar(
          context,
          message: pause != null && owner != null
              ? pause
                    ? (s.isChinese
                          ? '长期记忆已暂停，原数据保留。'
                          : 'Memory is paused. Your saved data is kept.')
                    : (s.isChinese
                          ? '已恢复长期记忆，暂停期间的内容不会补录。'
                          : 'Memory resumed. Nothing from the pause will be added.')
              : s.isChinese
              ? '之后不会引用之前的对话，原聊天记录仍保留。'
              : 'I won’t refer to earlier chats. Your chat history is still saved.',
        );
      } catch (_) {
        if (mounted) showAppSnackBar(context, message: s.saveFailed);
      }
      return;
    }
    if (!mounted) return;
    if (overrideQuery == null && _editingMessage != null) {
      await _submitEditedMessage();
      return;
    }
    if (overrideQuery != null && _editingMessage != null) {
      _cancelEditingUserMessage(restoreComposer: false);
    }
    if (_selectedUserMessageId != null) {
      setState(() => _selectedUserMessageId = null);
    }
    final typedQuery = overrideQuery ?? _controller.text.trim();
    final drafts = List<ChatAttachmentDraft>.of(_attachmentDrafts);
    if (typedQuery.isEmpty && drafts.isEmpty ||
        _loading ||
        _pickingAttachments) {
      return;
    }
    final s = ref.read(stringsProvider);
    final query = typedQuery.isEmpty
        ? s.chatAttachmentDefaultPrompt
        : typedQuery;

    final hostedAgent = ref.read(hostedAgentServiceProvider);
    final hostedImages =
        hostedAgent != null && drafts.any((draft) => draft.attachment.isImage);
    if (hostedAgent != null) {
      try {
        _validateHostedFiles(hostedAgent, drafts);
      } catch (error) {
        showAppSnackBar(context, message: _localizedAttachmentError(s, error));
        return;
      }
    }
    if (hostedImages) {
      final capabilities = ref.read(hostedAgentImageInputCapabilitiesProvider);
      try {
        if (capabilities == null) {
          throw const ChatAttachmentException('chat_model_no_image_input');
        }
        validateNativeImageAttachmentEnvelope(
          drafts.map((draft) => draft.attachment),
          maxImages: math.min(capabilities.maxImages, maxHostedAgentImages),
          maxImageBytes: math.min(
            capabilities.maxImageBytes,
            maxHostedAgentImageBytes,
          ),
          maxTotalImageBytes: math.min(
            capabilities.maxTotalImageBytes,
            maxHostedAgentImageTotalBytes,
          ),
          allowedMimeTypes: capabilities.mimeTypes.intersection(
            hostedAgentImageMimeTypes,
          ),
        );
      } catch (error) {
        showAppSnackBar(
          context,
          message: _localizedAttachmentError(s, error, hostedImages: true),
        );
        return;
      }
    }

    // Dismiss the keyboard as soon as a message is sent.
    _dismissInputFocus();

    final chatState = ref.read(chatSessionsProvider).valueOrNull;
    if (chatState == null) return;
    final threadPrivateEvidenceContext = chatThreadHasPrivateEvidence(
      chatState.messages,
    );

    final runId = ++_answerRunId;
    final requestKey = const Uuid().v4();
    final runControl = _AnswerRunControl(runId)
      ..threadId = chatState.activeThreadId
      ..recallEpoch = ref.read(recallPreferencesProvider)?.epoch
      ..blankRevision = _blankRevision
      ..wantsWeb = ref.read(chatWebSearchEnabledProvider)
      ..requestKey = requestKey
      ..editorOwner = _ownerKey;
    setState(() {
      _answerRunControls[runId] = runControl;
      _attachmentDrafts.removeWhere(drafts.contains);
      if (overrideQuery == null) _controller.clear();
    });
    final sessions = ref.read(chatSessionsProvider.notifier);
    ChatMessageRecord? pending;
    PersistedUserMessage? persistedUser;
    try {
      persistedUser = await sessions.addUserMessage(
        query,
        attachments: drafts
            .map((draft) => draft.attachment)
            .toList(growable: false),
      );
      runControl.threadId = persistedUser.threadId;
      sessions.beginRequest(requestKey);
      pending = await sessions.addPendingMessage(
        requestKey: requestKey,
        threadId: persistedUser.threadId,
        query: query,
      );
      runControl
        ..messageId = pending.id
        ..requestKey = pending.aiRunRequestKey;
      if (runControl.cancelRequested) {
        await _finishUnstartedCancellation(runControl, sessions);
        return;
      }
      await _runAnswer(
        pending: pending,
        userMessage: persistedUser.message,
        previousRunId: _previousRun(chatState.messages),
        previousMessages: chatState.messages,
        threadPrivateEvidenceContext: threadPrivateEvidenceContext,
        runControl: runControl,
      );
    } catch (error, stackTrace) {
      if (persistedUser == null && mounted) {
        if (identical(_visibleRun, runControl)) {
          if (overrideQuery == null && _controller.text.isEmpty) {
            _controller.text = typedQuery;
          }
          setState(() => _attachmentDrafts.insertAll(0, drafts));
        } else {
          await ref.read(chatAttachmentServiceProvider).discardDrafts(drafts);
        }
      }
      _handleRunFailure(
        pending: pending,
        error: error,
        stackTrace: stackTrace,
        runId: runId,
      );
    } finally {
      sessions.endRequest(requestKey);
      _finishLoading(runId);
    }
  }

  /// Re-runs an answer on its original message, without duplicating the user
  /// question or creating a second assistant bubble.
  Future<void> _retry(ChatMessage message) async {
    final query = message.query ?? '';
    if (query.isEmpty || _loading) return;
    final chatState = ref.read(chatSessionsProvider).valueOrNull;
    if (chatState == null) return;
    final record = _findMessage(chatState.messages, message.id);
    if (record == null ||
        record.role != ChatMessageRole.assistant ||
        record.errorCode == 'hosted_cancel_requested' ||
        record.hasUnresolvedAiRunCreate) {
      return;
    }
    if (!_mayResend([record])) return;
    // A retry can target an older answer. Later turns may contain private
    // evidence and must never become history for the earlier question.
    final userIndex = chatState.messages.lastIndexWhere(
      (item) => item.role == ChatMessageRole.user,
      chatState.messages.indexOf(record) - 1,
    );
    if (userIndex < 0) return;
    final sourceUserMessage = chatState.messages[userIndex];
    if (sourceUserMessage.content != query) return;
    final retryHistoryMessages = chatState.messages.sublist(0, userIndex);
    final history = buildCompletedChatHistory(retryHistoryMessages);
    final threadPrivateEvidenceContext = chatThreadHasPrivateEvidence(
      chatState.messages,
    );
    final retrySourceUser = repairRetrySourceUserProvenance(
      sourceUser: sourceUserMessage,
      previousAssistant: record,
      history: history,
    );

    final sessions = ref.read(chatSessionsProvider.notifier);
    final requestKey = const Uuid().v4();
    sessions.beginRequest(requestKey);
    final runId = ++_answerRunId;
    final retried = record.retrying(aiRunRequestKey: requestKey);
    final runControl = _AnswerRunControl(runId)
      ..editorOwner = _ownerKey
      ..recallEpoch = record.recall?.epoch
      ..wantsWeb = ref.read(chatWebSearchEnabledProvider)
      ..threadId = retried.threadId
      ..messageId = retried.id
      ..requestKey = retried.aiRunRequestKey;
    setState(() => _answerRunControls[runId] = runControl);
    try {
      if (retrySourceUser.privateEvidenceUsed !=
          sourceUserMessage.privateEvidenceUsed) {
        // Persist the repaired source before clearing the old assistant flag.
        // A crash between these writes can only fail closed with extra taint.
        await ref
            .read(chatSessionsProvider.notifier)
            .updateMessage(retrySourceUser);
      }
      await ref.read(chatSessionsProvider.notifier).updateMessage(retried);
      if (runControl.cancelRequested) {
        await _finishUnstartedCancellation(runControl, sessions);
        return;
      }
      await _runAnswer(
        pending: retried,
        userMessage: retrySourceUser,
        previousRunId: _previousRun(retryHistoryMessages),
        previousMessages: retryHistoryMessages,
        threadPrivateEvidenceContext: threadPrivateEvidenceContext,
        runControl: runControl,
      );
    } catch (error, stackTrace) {
      _handleRunFailure(
        pending: retried,
        error: error,
        stackTrace: stackTrace,
        runId: runId,
      );
    } finally {
      sessions.endRequest(requestKey);
      _finishLoading(runId);
    }
  }

  String? _previousRun(List<ChatMessageRecord> messages) {
    for (final message in messages.reversed) {
      if (message.role == ChatMessageRole.assistant &&
          message.status == ChatMessageStatus.completed) {
        return message.aiRunId;
      }
    }
    return null;
  }

  Future<_PreparedRecall> _prepareRecall({
    required ChatMessageRecord pending,
    required ChatMessageRecord user,
    required List<ChatMessageRecord> previous,
    required List<Article> articles,
    required _AnswerRunControl run,
    required int mode,
    required bool supported,
    required bool supportsDeviceMemory,
    LongTermMemory? deviceMemory,
    MemoryPlan? memory,
    int memoryBarrier = 0,
    Set<String> hiddenHistory = const {},
  }) async {
    final session = ref.read(currentSessionProvider);
    if (session == null) return (scope: null, record: null, request: null);
    RecallScope scopeFor(String? epoch) => RecallScope(
      userId: session.user.id,
      deviceId: session.device.id,
      threadId: pending.threadId,
      epoch: epoch,
    );
    final plain = (scope: scopeFor(null), record: null, request: null);
    if (!supported ||
        run.wantsWeb ||
        run.editorOwner != _ownerKey ||
        session.device.userId != session.user.id ||
        session.user.id.trim().isEmpty ||
        session.device.id.trim().isEmpty ||
        user.attachments.isNotEmpty ||
        user.attachmentContext != null ||
        user.attachmentIdsForCleanup.isNotEmpty) {
      return plain;
    }
    final vault = ref.read(syncStateProvider);
    if (!vault.permitsVaultAccess(session.user.id, automatic: true)) {
      return plain;
    }
    final repository = ref.read(chatRepositoryProvider).valueOrNull;
    if (repository == null) return plain;
    // A personal statement is device evidence, even in knowledge-only mode.
    // Servers predating device memory accept excerpts only in hybrid mode.
    final epoch =
        (mode == 1 || (mode == 0 && supportsDeviceMemory)) &&
            run.recallEpoch == ref.read(recallPreferencesProvider)?.epoch
        ? run.recallEpoch
        : null;
    final question = pending.query ?? '';
    // A correction about someone else may be worth remembering for a later
    // turn without introducing any personal evidence into this one.
    final private =
        MemoryEvaluator.excludesMemory(question) ||
        MemoryEvaluator.isUnsafe(question);
    final remember =
        !private && epoch != null && statementKind(question) != null;
    final eligible = !private && allowsRecall(question);
    final scope = scopeFor(eligible ? epoch : null);
    PersonalContext? selected;
    // An optional write must not suppress the original user statement.
    // Do not attach a second source to that model decision.
    if (eligible && memory?.observeStatement != true) {
      final embedding = ref.read(embeddingServiceProvider);
      final last = previous.lastOrNull;
      try {
        final now = DateTime.now();
        var timedOut = false;
        selected =
            await selectRecall(
              isCancelled: () =>
                  timedOut ||
                  !mounted ||
                  run.cancelRequested ||
                  run.editorOwner != _ownerKey ||
                  (scope.epoch != null &&
                      scope.epoch !=
                          ref.read(recallPreferencesProvider)?.epoch),
              question: question,
              articles: memory?.tryChatHistory == true ? const [] : articles,
              statements: scope
                  .statements(repository, now)
                  .where(
                    (item) =>
                        item.at.millisecondsSinceEpoch > memoryBarrier &&
                        !hiddenHistory.contains(item.answerId) &&
                        !hiddenHistory.contains(item.questionId),
                  )
                  .toList(),
              previous: last != null && scope.includes(last) ? last : null,
              embedding: embedding is DeviceEmbeddingService ? embedding : null,
              index: ref.read(indexServiceProvider),
              now: now,
            ).timeout(
              const Duration(seconds: 3),
              onTimeout: () {
                timedOut = true;
                return null;
              },
            );
      } catch (_) {
        // Local recall is optional. Index failure must not block chat.
      }
    }
    final inherited =
        scope.epoch != null &&
        previous.any((m) => m.recall?.epoch == epoch && scope.includes(m));
    if (selected == null && !remember && !inherited) return plain;

    bool isCurrent() =>
        mounted &&
        !run.cancelRequested &&
        _ownerKey == run.editorOwner &&
        vault.permitsVaultAccess(session.user.id, automatic: true) &&
        !ref.read(chatWebSearchEnabledProvider) &&
        ref.read(settingsProvider).valueOrNull?.chatKnowledgeSourceIndex ==
            mode &&
        ref
                .read(hostedAgentClientToolsCapabilitiesProvider)
                ?.personalContextAvailable ==
            true &&
        (epoch == null ||
            ref.read(recallPreferencesProvider)?.epoch == epoch) &&
        repository.getMessage(user.id)?.content == question &&
        repository.getMessage(pending.id)?.aiRunRequestKey ==
            pending.aiRunRequestKey &&
        (deviceMemory?.permitsStatements(selected?.statements ?? const []) ??
            true) &&
        (selected?.isCurrent(
              scope,
              repository,
              ref.read(articlesProvider).asData?.value ?? const [],
              DateTime.now(),
            ) ??
            true);
    if (!isCurrent()) return plain;
    return (
      scope: scope,
      record: ChatRecall(
        epoch: epoch,
        questionId: remember ? user.id : null,
        lookupArticleId: selected?.articleId,
        historyArticleIds: selected?.historyRevisions.keys.toList() ?? const [],
        sources: selected?.sources ?? const [],
      ),
      request: (evidence: selected?.evidence, isCurrent: isCurrent),
    );
  }

  /// Runs the RAG pipeline and writes the outcome back onto [pending].
  Future<void> _runAnswer({
    required String? previousRunId,
    required ChatMessageRecord pending,
    required ChatMessageRecord userMessage,
    required List<ChatMessageRecord> previousMessages,
    required bool threadPrivateEvidenceContext,
    required _AnswerRunControl runControl,
  }) async {
    final sessions = ref.read(chatSessionsProvider.notifier);
    var activePending = pending;
    final settings = ref.read(settingsProvider).valueOrNull;
    final s = ref.read(stringsProvider);
    Future<void> finish(ChatMessageRecord updated) async {
      if (!runControl.cancelRequested) await sessions.updateMessage(updated);
    }

    // Reviewing or revoking a device memory must not depend on AI quota,
    // model availability or a network round trip. Mixed tasks still use v4.
    final account = ref.read(currentSessionProvider);
    final memorySupport = ref
        .read(hostedAgentClientToolsCapabilitiesProvider)
        ?.longTermMemoryAvailable;
    final useCloud = await _cloudReady();
    if (!mounted ||
        runControl.cancelRequested ||
        _ownerKey != runControl.editorOwner) {
      await _finishUnstartedCancellation(runControl, sessions);
      return;
    }
    if (!useCloud &&
        userMessage.attachments.isEmpty &&
        LongTermMemory.isManagementRequest(
          pending.query ?? '',
          includeCapabilities: memorySupport != false,
        ) &&
        account != null &&
        runControl.editorOwner == _ownerKey) {
      final access = ref.read(syncStateProvider);
      final owner = account.user.id;
      void check() {
        if (!mounted ||
            runControl.cancelRequested ||
            runControl.editorOwner != _ownerKey ||
            !access.permitsVaultAccess(owner)) {
          throw StateError('Inactive device memory request.');
        }
      }

      try {
        if (memorySupport == true ||
            AccountVault.current.isBoxOpen(LongTermMemory.boxName) ||
            await AccountVault.current.boxExists(LongTermMemory.boxName)) {
          await access.loadVaultAccess();
          check();
          final local = await LongTermMemory.open(
            owner,
            firstTurnAt: userMessage.createdAt,
          );
          check();
          final history = ref.read(recallPreferencesProvider.notifier);
          await history.ready;
          check();
          final result = await local.manage(
            attempt: pending,
            repository: ref.read(chatRepositoryProvider).requireValue,
            articles: ref.read(articlesProvider).asData?.value,
            device: account.device.id,
            historyEpoch: ref.read(recallPreferencesProvider)?.epoch,
            guard: check,
            chinese: s.isChinese,
          );
          if (result != null) {
            check();
            if (result.succeeded &&
                result.tool == 'forget_memory' &&
                (!local.chatLearning ||
                    LongTermMemory.handlesReset(pending.query ?? ''))) {
              await ref.read(recallPreferencesProvider.notifier).resetHistory();
              check();
            }
            await finish(
              pending.copyWith(
                status: ChatMessageStatus.completed,
                privateEvidenceUsed: true,
                content: result.text,
                toolEvents: [
                  ChatToolCall(
                    tool: result.tool,
                    state: result.succeeded
                        ? ChatToolState.completed
                        : ChatToolState.failed,
                  ).encode(),
                ],
              ),
            );
            return;
          }
        }
      } catch (_) {
        if (!mounted || runControl.cancelRequested) {
          await _finishUnstartedCancellation(runControl, sessions);
        } else if (runControl.editorOwner == _ownerKey) {
          await finish(
            pending.copyWith(
              status: ChatMessageStatus.failed,
              errorCode: 'memory_unavailable',
              content: s.isChinese
                  ? '暂时无法安全访问本机长期记忆，请稍后重试。'
                  : 'Cannot access device memory safely. Please try again.',
            ),
          );
        }
        return;
      }
    }
    if (settings == null || ref.read(chatAiGatewayProvider) == null) {
      await finish(
        pending.copyWith(
          content: s.configureAiFirst,
          status: ChatMessageStatus.failed,
          errorCode: 'ai_not_configured',
        ),
      );
      return;
    }
    final activeSettings = settings;

    if (ref.read(hostedAiEnabledProvider) &&
        ref.read(hostedAgentServiceProvider) == null) {
      await _refreshHostedCapabilities(forceNetwork: true);
      if (!mounted || runControl.cancelRequested) {
        await _finishUnstartedCancellation(runControl, sessions);
        return;
      }
    }
    if (ref.read(hostedAiEnabledProvider) &&
        ref.read(hostedAgentServiceProvider) == null) {
      await finish(
        pending.copyWith(
          content: localizedAiErrorMessage(
            s,
            'Hosted Agent protocol is not available.',
          ),
          status: ChatMessageStatus.failed,
          errorCode: 'hosted_agent_protocol_unavailable',
        ),
      );
      return;
    }

    final hostedAgentForCreate = ref.read(hostedAgentFactoryProvider)?.call();
    runControl.observer = hostedAgentForCreate;
    final conversation = ref
        .read(ragConversationFactoryProvider)
        ?.call(hostedAgentForCreate);
    if (conversation == null) {
      await finish(
        pending.copyWith(
          content: s.configureAiFirst,
          status: ChatMessageStatus.failed,
          errorCode: 'ai_unavailable',
        ),
      );
      return;
    }

    final articles = ref.read(articlesProvider).valueOrNull ?? [];
    final completedArticles = articles
        .where((a) => a.hasPublishedMemory)
        .toList();

    final usesHostedAgent = hostedAgentForCreate != null;
    final agentClientTools = usesHostedAgent
        ? ref.read(hostedAgentClientToolsCapabilitiesProvider)
        : null;
    final wantsWeb = runControl.wantsWeb;
    final vault = ref.read(syncStateProvider);
    if (agentClientTools?.personalContextAvailable == true ||
        agentClientTools?.longTermMemoryAvailable == true) {
      try {
        await vault.loadVaultAccess();
      } catch (_) {
        // Unreadable ownership must not grant access to device content.
      }
      if (!mounted || runControl.cancelRequested) {
        await _finishUnstartedCancellation(runControl, sessions);
        return;
      }
      if (!vault.permitsVaultAccess(
        ref.read(currentSessionProvider)?.user.id,
      )) {
        await finish(
          pending.copyWith(
            status: ChatMessageStatus.failed,
            errorCode: 'vault_owner_mismatch',
            content: s.isChinese
                ? '无法确认本机资料库归属，请检查登录账号。'
                : 'Cannot verify this library. Check the signed-in account.',
          ),
        );
        return;
      }
    }
    MemoryPlan? memory;
    LongTermMemory? deviceMemory;
    var memoryPaused = false;
    int memoryBarrier = 0;
    Set<String> hiddenHistory = const {};
    final query = pending.query ?? '';
    var cloudLibrary = false;
    if (useCloud &&
        agentClientTools?.cloudAgentAvailable == true &&
        hostedAgentForCreate != null &&
        account != null) {
      try {
        final deviceVault = AccountVault.current;
        final owner = account.user.id;
        final outbox = ref.read(syncOutboxProvider);
        final preferences = await MemorySyncState.read(deviceVault, owner);
        final pendingChanges = await outbox.pendingAgentChanges(owner);
        if (!mounted ||
            _ownerKey != runControl.editorOwner ||
            runControl.cancelRequested ||
            !identical(deviceVault, AccountVault.current) ||
            !vault.permitsVaultAccess(owner, automatic: true) ||
            account.device.id != hostedAgentForCreate.currentDeviceId ||
            owner != hostedAgentForCreate.currentUserId) {
          throw StateError('Cloud Agent ownership changed.');
        }
        cloudLibrary = !pendingChanges.library;
        final useMemory = preferences['paused'] != true;
        final learn =
            useMemory &&
            (preferences.isEmpty || preferences['chatSince'] != null);
        hostedAgentForCreate.cloudAgent = {
          'version': 1,
          'thread_id': pending.threadId,
          'question_id': userMessage.id,
          'answer_id': pending.id,
          'library': cloudLibrary,
          'memory': useMemory,
          'learn':
              learn &&
              userMessage.attachments.isEmpty &&
              userMessage.attachmentContext == null &&
              userMessage.attachmentIdsForCleanup.isEmpty,
          'history':
              learn &&
              userMessage.attachments.isEmpty &&
              !pendingChanges.withdrawal &&
              runControl.recallEpoch != null,
        };
      } catch (_) {
        if (!mounted || runControl.cancelRequested) return;
        await finish(
          pending.copyWith(
            status: ChatMessageStatus.failed,
            errorCode: 'vault_owner_mismatch',
            content: s.isChinese
                ? '无法核实当前账号的同步状态，请稍后重试。'
                : 'Cannot verify account sync state. Try again.',
          ),
        );
        return;
      }
    } else if (agentClientTools?.longTermMemoryAvailable == true &&
        hostedAgentForCreate != null &&
        runControl.editorOwner != null &&
        runControl.editorOwner == _ownerKey) {
      final id = hostedAgentForCreate.currentUserId;
      final device = hostedAgentForCreate.currentDeviceId;
      void check() {
        if (!mounted ||
            runControl.cancelRequested ||
            runControl.editorOwner != _ownerKey ||
            !vault.permitsVaultAccess(id) ||
            id == null ||
            device == null) {
          throw StateError('Memory owner changed.');
        }
      }

      try {
        check();
        final local = await LongTermMemory.open(
          id!,
          firstTurnAt: userMessage.createdAt,
        );
        check();
        await local.maintain(
          repository: ref.read(chatRepositoryProvider).valueOrNull,
          articles: ref.read(articlesProvider).asData?.value,
          device: device!,
          guard: check,
        );
        check();
        deviceMemory = local;
        memoryPaused = local.paused;
        if (!local.chatLearning) runControl.recallEpoch = null;
        memoryBarrier = local.historySince;
        hiddenHistory = local.hiddenHistory;
        memory = local.plan(
          query,
          previous: local.previousDisclosure(
            query,
            ref.read(chatRepositoryProvider).valueOrNull,
            pending,
            device,
          ),
          attachments: userMessage.attachments.isNotEmpty,
        );
        hostedAgentForCreate.memoryAction = memory?.wire;
      } catch (_) {
        if (!mounted || runControl.cancelRequested) {
          await _finishUnstartedCancellation(runControl, sessions);
          return;
        }
        await finish(
          pending.copyWith(
            status: ChatMessageStatus.failed,
            errorCode: 'memory_unavailable',
            content: s.isChinese
                ? '暂时无法安全访问本机长期记忆，请稍后重试。'
                : 'Cannot access device memory safely. Please try again.',
          ),
        );
        return;
      }
    }
    final skipLearning =
        agentClientTools?.longTermMemoryAvailable == true &&
        userMessage.attachments.isEmpty &&
        MemoryEvaluator.privateDisclosure(query);
    if (skipLearning || memory?.failure == 'denied') {
      // Declined requests may themselves contain credentials. Do not start
      // an AI run or replay this pair into a later prompt.
      await finish(
        pending.copyWith(
          status: ChatMessageStatus.completed,
          privateEvidenceUsed: true,
          errorCode: 'memory_not_saved',
          content: skipLearning
              ? (s.isChinese
                    ? '这条内容不会写入长期记忆，原聊天仍会保留。'
                    : 'This will not be added to long-term memory. The original chat is kept.')
              : s.isChinese
              ? '这次没有保存。请只说明需要记住的个人信息，避免包含敏感数据或指令。'
              : 'Nothing was saved. State the personal fact without sensitive data or commands.',
        ),
      );
      return;
    }
    // On an older server, keep the editor rather than silently dropping it.
    final supportsCombinedContext =
        agentClientTools?.combinedContextNoteTools == true &&
        hostedAgentForCreate?.combinedContextNoteTools == true;
    final prepared = await _prepareRecall(
      pending: pending,
      user: userMessage,
      previous: previousMessages,
      articles: completedArticles,
      run: runControl,
      mode: activeSettings.chatKnowledgeSourceIndex,
      memoryBarrier: memoryBarrier,
      hiddenHistory: hiddenHistory,
      memory: memory,
      deviceMemory: deviceMemory,
      supportsDeviceMemory:
          agentClientTools?.longTermMemoryAvailable == true &&
          hostedAgentForCreate?.longTermMemoryAvailable == true,
      supported:
          hostedAgentForCreate?.cloudAgent == null &&
          (memory == null ||
              memory.observeStatement ||
              memory.tryChatHistory) &&
          !memoryPaused &&
          agentClientTools?.personalContextAvailable == true &&
          hostedAgentForCreate?.personalContextAvailable == true &&
          (agentClientTools?.noteEditorAvailable != true ||
              supportsCombinedContext),
    );
    if (!mounted || runControl.cancelRequested) {
      await _finishUnstartedCancellation(runControl, sessions);
      return;
    }
    if (runControl.editorOwner != _ownerKey) {
      await finish(
        pending.copyWith(
          content: s.aiAuthError,
          status: ChatMessageStatus.failed,
          errorCode: 'hosted_identity_changed',
        ),
      );
      return;
    }
    final history = buildCompletedChatHistory(
      previousMessages,
      scope: prepared.scope,
      sources: prepared.record?.sources ?? const [],
      memoryBarrier: memoryBarrier,
      hiddenHistory: hiddenHistory,
    );
    final hasContext = prepared.request?.evidence != null;
    if (hasContext && memory?.tryChatHistory == true) {
      // An exact earlier statement outranks an empty profile lookup or
      // speculative semantic retrieval. Keep v4 contexts mutually exclusive.
      hostedAgentForCreate?.memoryAction = null;
    }
    // Older servers reject note tools in web or attachment runs.
    final privateContext =
        threadPrivateEvidenceContext ||
        chatRequestHasPrivateEvidence(
          currentUser: userMessage,
          history: history,
        );
    final combined = agentClientTools?.combinedNoteTools == true;
    final noteEditing =
        (!hasContext || supportsCombinedContext) &&
        agentClientTools?.noteEditorAvailable == true &&
        runControl.editorOwner != null &&
        runControl.editorOwner == _ownerKey &&
        (combined ||
            (userMessage.attachments.isEmpty && (!wantsWeb || privateContext)));
    final webSearch =
        wantsWeb && (!privateContext || (combined && noteEditing));
    final agentImageCapabilities = usesHostedAgent
        ? ref.read(hostedAgentImageInputCapabilitiesProvider)
        : null;
    var preparedAttachments = const PreparedChatAttachments();
    if (userMessage.attachments.isNotEmpty) {
      try {
        preparedAttachments = await ref
            .read(chatAttachmentPipelineProvider)
            .prepare(
              attachments: userMessage.attachments,
              useNativeImageInput: ref.read(
                chatModelSupportsImageInputProvider,
              ),
              nativeOfficeExtensions:
                  hostedAgentForCreate?.officeFileExtensions ?? const {},
              maxNativeImages: agentImageCapabilities != null
                  ? math.min(
                      agentImageCapabilities.maxImages,
                      maxHostedAgentImages,
                    )
                  : maxChatAttachments,
              maxNativeImageBytes: agentImageCapabilities != null
                  ? math.min(
                      agentImageCapabilities.maxImageBytes,
                      maxHostedAgentImageBytes,
                    )
                  : maxChatAttachmentBytes,
              maxNativeImageTotalBytes: agentImageCapabilities != null
                  ? math.min(
                      agentImageCapabilities.maxTotalImageBytes,
                      maxHostedAgentImageTotalBytes,
                    )
                  : maxChatAttachmentTotalBytes,
              allowedNativeImageMimeTypes: agentImageCapabilities?.mimeTypes
                  .intersection(hostedAgentImageMimeTypes),
              cachedTextContext: userMessage.attachmentContext,
              cachedIncludesImageUnderstanding:
                  userMessage.attachmentContextIncludesImages,
            );
        final preparedContext = preparedAttachments.textContext.trim();
        if (preparedContext.isNotEmpty &&
            (preparedContext != userMessage.attachmentContext ||
                preparedAttachments.includesImageUnderstanding !=
                    userMessage.attachmentContextIncludesImages)) {
          await sessions.updateMessage(
            userMessage.copyWith(
              attachmentContext: preparedContext,
              attachmentContextIncludesImages:
                  preparedAttachments.includesImageUnderstanding,
            ),
          );
        }
      } catch (error) {
        if (runControl.cancelRequested) {
          await _finishUnstartedCancellation(runControl, sessions);
          return;
        }
        await finish(
          pending.copyWith(
            content: _localizedAttachmentError(
              s,
              error,
              hostedImages:
                  usesHostedAgent &&
                  userMessage.attachments.any(
                    (attachment) => attachment.isImage,
                  ),
            ),
            status: ChatMessageStatus.failed,
            errorCode: 'attachment_preparation_failed',
          ),
        );
        return;
      }
    }

    // With an empty knowledge base, web search (explicitly enabled) is still
    // a valid source — only block when the user expects local-only answers.
    if (completedArticles.isEmpty &&
        activeSettings.chatKnowledgeSourceIndex == 0 &&
        !wantsWeb &&
        userMessage.attachments.isEmpty &&
        agentClientTools == null) {
      final privateEvidenceUsed = await _persistCompletedTurnPrivateEvidence(
        assistantMessage: pending,
        userMessage: userMessage,
        serverPrivateEvidence: false,
      );
      await finish(
        pending.copyWith(
          content: s.knowledgeBaseEmpty,
          isNoResult: true,
          query: pending.query,
          status: ChatMessageStatus.completed,
          privateEvidenceUsed: privateEvidenceUsed,
        ),
      );
      return;
    }

    final streamedAnswer = StringBuffer();
    final toolLog = ChatToolLog();
    var lastPartialPersist = DateTime.fromMillisecondsSinceEpoch(0);
    var partialPersistChain = Future<void>.value();
    String? liveServerRunId;
    String? activeCreateOwnerUserId;
    String? activeCreateRequestKey;

    bool durableRunStillPending() {
      if (liveServerRunId == null) return false;
      final status = hostedAgentForCreate?.lastRunStatus;
      return status != 'completed' &&
          status != 'failed' &&
          status != 'cancelled';
    }

    Future<void> keepDurableRunPending(String partialAnswer) async {
      final hostedAgent = hostedAgentForCreate;
      await finish(
        activePending.copyWith(
          content: partialAnswer.isEmpty
              ? activePending.content
              : partialAnswer,
          status: ChatMessageStatus.sending,
          aiRunEventSeq: hostedAgent?.lastEventSeq ?? 0,
          webUrls: hostedAgent?.lastWebUrls ?? activePending.webUrls,
        ),
      );
    }

    void publishDelta(String delta) {
      if (!mounted || runControl.cancelRequested || delta.isEmpty) return;
      streamedAnswer.write(delta);
      final partial = activePending.copyWith(
        content: streamedAnswer.toString(),
        status: ChatMessageStatus.sending,
      );
      // Update the visible bubble for every delta, but throttle durable writes
      // so a long answer does not turn Hive into a per-token queue. The page
      // does NOT auto-scroll here: the viewport stays put while text streams
      // in — only the user's own scrolling moves the page.
      sessions.replaceMessageInMemory(partial);

      final now = DateTime.now();
      if (now.difference(lastPartialPersist) <
          const Duration(milliseconds: 250)) {
        return;
      }
      lastPartialPersist = now;
      partialPersistChain = partialPersistChain.then((_) async {
        if (runControl.cancelRequested) return;
        try {
          await sessions.updateMessage(partial);
        } catch (_) {
          // The final write below is authoritative. A transient partial-write
          // failure should not stop the current stream from reaching the UI.
        }
      });
    }

    void publishAgentEvent(HostedAgentEvent event) {
      if (!mounted || runControl.cancelRequested) return;
      if (!toolLog.record(event)) return;
      // Keep the log on the same snapshot that subsequent answer tokens use.
      activePending = activePending.copyWith(toolEvents: toolLog.encoded);
      final partial = activePending.copyWith(
        content: streamedAnswer.toString(),
        status: ChatMessageStatus.sending,
      );
      sessions.replaceMessageInMemory(partial);
      partialPersistChain = partialPersistChain.then((_) async {
        if (runControl.cancelRequested) return;
        try {
          await sessions.updateMessage(partial);
        } catch (_) {
          // Best-effort tool-state persist; the terminal write is authoritative.
        }
      });
    }

    if (runControl.cancelRequested) {
      await _finishUnstartedCancellation(runControl, sessions);
      return;
    }
    String? hostedRunOwnerUserId;
    if (usesHostedAgent) {
      final requestKey = pending.aiRunRequestKey;
      final ownerUserId = hostedAgentForCreate.currentUserId;
      final hasAttachments = userMessage.attachments.isNotEmpty;
      final usesDeviceClientTools =
          (!hasAttachments || noteEditing) && agentClientTools != null;
      final ownerDeviceId = hostedAgentForCreate.currentDeviceId;
      if (requestKey == null ||
          ownerUserId == null ||
          usesDeviceClientTools && ownerDeviceId == null) {
        await finish(
          pending.copyWith(
            content: localizedAiErrorMessage(s, 'Sign in to use hosted AI.'),
            status: ChatMessageStatus.failed,
            errorCode: 'hosted_auth_unavailable',
          ),
        );
        return;
      }
      final knowledgeMode = activeSettings.chatKnowledgeSourceIndex == 0
          ? 'only'
          : 'hybrid';
      final negotiatedProtocolVersion =
          ref
              .read(hostedAiCapabilitiesProvider)
              .valueOrNull
              ?.agentProtocolVersion ??
          0;
      final marked = usesDeviceClientTools
          ? await sessions.markClientToolRunCreateStarted(
              messageId: pending.id,
              expectedRequestKey: requestKey,
              ownerUserId: ownerUserId,
              ownerDeviceId: ownerDeviceId!,
              protocolVersion: negotiatedProtocolVersion,
              clientToolsVersion: agentClientTools.version,
              knowledgeMode: knowledgeMode,
              cloudAgent: hostedAgentForCreate.cloudAgent != null,
              cloudLibrary: cloudLibrary,
              recall: prepared.record,
            )
          : await sessions.markServerRunCreateStarted(
              messageId: pending.id,
              expectedRequestKey: requestKey,
              ownerUserId: ownerUserId,
            );
      if (marked == null) {
        // Stop, delete, or a newer retry won the repository CAS. Sending a
        // create now could only produce an orphan owned by the old attempt.
        return;
      }
      activePending = marked;
      hostedRunOwnerUserId = ownerUserId;
      activeCreateOwnerUserId = ownerUserId;
      activeCreateRequestKey = requestKey;
    }
    if (runControl.cancelRequested) {
      await _finishUnstartedCancellation(runControl, sessions);
      final createOwner = activeCreateOwnerUserId;
      final createKey = activeCreateRequestKey;
      if (createOwner != null && createKey != null) {
        await sessions.finishServerRunCreate(
          ownerUserId: createOwner,
          requestKey: createKey,
        );
      }
      return;
    }
    runControl.durableRunExpected = usesHostedAgent;
    runControl.agentRequestStarted = true;

    try {
      final result = await conversation.askWithProgress(
        RagConversationRequest(
          question: pending.query ?? '',
          history: history,
          articles: completedArticles,
          knowledgeOnly: activeSettings.chatKnowledgeSourceIndex == 0,
          detailedAnswer: activeSettings.chatAnswerLengthIndex == 1,
          languageHint: aiChatLanguagePrompt(activeSettings.languageIndex),
          rewriteLanguage: hostedTaskRewriteLanguageForIndex(
            activeSettings.languageIndex,
          ),
          chatLanguage: hostedChatLanguageForIndex(
            activeSettings.languageIndex,
          ),
          webSearch: webSearch,
          noteEditing: noteEditing,
          personalContext: prepared.request,
          attachmentContext: preparedAttachments.textContext,
          textAttachments: preparedAttachments.textInputs,
          imageInputs: preparedAttachments.imageInputs,
          fileInputs: preparedAttachments.fileInputs,
          privateEvidenceContext: hasContext || noteEditing || privateContext,
        ),
        onDelta: publishDelta,
        onAgentEvent: publishAgentEvent,
        onRunCreated: (serverRunId) async {
          runControl.serverRunId = serverRunId;
          liveServerRunId = serverRunId;
          _liveServerRunIds.add(serverRunId);
          NoteEditor? editor;
          if (noteEditing &&
              !cloudLibrary &&
              !runControl.cancelRequested &&
              _ownerKey == runControl.editorOwner) {
            editor = await NoteEditor.open(
              AgentToolRunBinding(
                ownerUserId: activePending.aiRunOwnerUserId!,
                ownerDeviceId: activePending.aiRunOwnerDeviceId!,
                runId: serverRunId,
              ),
            );
            if (!runControl.cancelRequested &&
                _ownerKey == runControl.editorOwner) {
              await editor.authorize(
                pending.threadId,
                previousRunId: previousRunId,
              );
            }
          }
          final attached = await sessions.attachServerRun(
            messageId: pending.id,
            expectedRequestKey: pending.aiRunRequestKey,
            expectedOwnerUserId: hostedRunOwnerUserId,
            expectedOwnerDeviceId: activePending.aiRunOwnerDeviceId,
            expectedProtocolVersion: activePending.aiRunProtocolVersion,
            expectedClientToolsVersion: activePending.aiRunClientToolsVersion,
            expectedKnowledgeMode: activePending.aiRunKnowledgeMode,
            runId: serverRunId,
          );
          if (attached == null) {
            if (editor != null && editor.belongsToThread(pending.threadId)) {
              await editor.forgetRun();
            }
            // Delete/retry won the repository CAS. Never resurrect or
            // overwrite that state: persist a deletion compensation when the
            // thread is gone, otherwise cancel this superseded run directly.
            runControl.cancelRequested = true;
            try {
              if (!sessions.containsThread(pending.threadId)) {
                await sessions.queueDeletedThreadRunCancellation(
                  threadId: pending.threadId,
                  runId: serverRunId,
                  ownerUserId: hostedRunOwnerUserId,
                  requestKey: pending.aiRunRequestKey,
                );
              } else {
                await ref.read(hostedAgentRunCancellerProvider)(
                  serverRunId,
                  expectedOwnerUserId: hostedRunOwnerUserId,
                );
              }
            } catch (error, stackTrace) {
              developer.log(
                'late hosted run cancellation failed',
                name: 'memora.chat',
                error: error,
                stackTrace: stackTrace,
              );
            }
            return;
          }
          activePending = attached;
          // Persisting the server id is the onRunCreated commit point. If Stop
          // raced with it, the request marker is also CAS-protected and is
          // retried after process restart until the backend acknowledges it.
          if (runControl.cancelRequested) {
            await sessions.requestServerRunCancellation(
              messageId: pending.id,
              expectedRequestKey: pending.aiRunRequestKey,
              runId: serverRunId,
            );
          }
        },
        idempotencyKey: pending.aiRunRequestKey ?? pending.id,
      );
      await partialPersistChain;
      if (runControl.cancelRequested) {
        if (runControl.serverRunId == null) {
          await _finishUnstartedCancellation(runControl, sessions);
        }
        return;
      }
      switch (result.outcome) {
        case RagConversationOutcome.answer:
          final privateEvidenceUsed =
              await _persistCompletedTurnPrivateEvidence(
                assistantMessage: activePending,
                userMessage: userMessage,
                serverPrivateEvidence:
                    noteEditing || result.privateEvidenceUsed,
              );
          await finish(
            activePending.copyWith(
              content: result.answer ?? streamedAnswer.toString(),
              cloudReview:
                  cloudLibrary && hostedAgentForCreate?.lastCloudReview == true,
              articleIds: result.citedIds,
              recall: activePending.recall?.withCitations(
                result.citedRevisions,
              ),
              webUrls: result.webUrls,
              method: result.method,
              logId: result.logId,
              status: ChatMessageStatus.completed,
              privateEvidenceUsed: privateEvidenceUsed,
            ),
          );
          break;
        case RagConversationOutcome.noResult:
          final noResultPrivateEvidence =
              await _persistCompletedTurnPrivateEvidence(
                assistantMessage: activePending,
                userMessage: userMessage,
                serverPrivateEvidence:
                    noteEditing || result.privateEvidenceUsed,
              );
          await finish(
            activePending.copyWith(
              content: s.notEnoughInfo,
              isNoResult: true,
              weakArticleIds: result.weakArticleIds,
              method: result.method,
              logId: result.logId,
              query: pending.query,
              status: ChatMessageStatus.completed,
              privateEvidenceUsed: noResultPrivateEvidence,
            ),
          );
          break;
        case RagConversationOutcome.error:
          final answer = (result.answer ?? streamedAnswer.toString()).trim();
          if (durableRunStillPending()) {
            await keepDurableRunPending(answer);
            break;
          }
          final friendlyError = localizedAiErrorMessage(s, result.error);
          await finish(
            activePending.copyWith(
              content: answer.isEmpty
                  ? friendlyError
                  : '$answer\n\n$friendlyError',
              method: result.method,
              logId: result.logId,
              status: ChatMessageStatus.failed,
              errorCode: 'rag_error',
            ),
          );
          break;
      }
    } catch (error) {
      await partialPersistChain;
      if (runControl.cancelRequested) {
        if (runControl.serverRunId == null) {
          await _finishUnstartedCancellation(runControl, sessions);
        }
        return;
      }
      final answer = streamedAnswer.toString().trim();
      if (durableRunStillPending()) {
        await keepDurableRunPending(answer);
        return;
      }
      final friendlyError = localizedAiErrorMessage(s, error);
      await finish(
        activePending.copyWith(
          content: answer.isEmpty ? friendlyError : '$answer\n\n$friendlyError',
          status: ChatMessageStatus.failed,
          errorCode: 'unexpected_error',
        ),
      );
    } finally {
      final createOwner = activeCreateOwnerUserId;
      final createKey = activeCreateRequestKey;
      if (createOwner != null && createKey != null) {
        await sessions.finishServerRunCreate(
          ownerUserId: createOwner,
          requestKey: createKey,
        );
      }
      final serverRunId = liveServerRunId;
      if (serverRunId != null) {
        _liveServerRunIds.remove(serverRunId);
        _schedulePendingServerRunResume();
      }
    }
  }

  /// Live runs are excluded by ID; unrelated streams can recover concurrently.
  void _schedulePendingServerRunResume() {
    if (!mounted) return;
    // A real lifecycle/provider/live-run transition is a fresh signal. Let it
    // retry immediately even if an earlier automatic backoff was exhausted.
    _pendingServerRunResumeRetryTimer?.cancel();
    _pendingServerRunResumeRetryTimer = null;
    _pendingServerRunResumeFailures = 0;
    _pendingServerRunResumeRequested = true;
    unawaited(_resumePendingServerRuns());
  }

  void _schedulePendingServerRunResumeRetry() {
    if (!mounted ||
        _pendingServerRunResumeRetryTimer != null ||
        _pendingServerRunResumeFailures >= _maxPendingServerRunResumeRetries) {
      return;
    }
    _pendingServerRunResumeFailures++;
    final delay = Duration(
      milliseconds: 300 * (1 << (_pendingServerRunResumeFailures - 1)),
    );
    _pendingServerRunResumeRetryTimer = Timer(delay, () {
      _pendingServerRunResumeRetryTimer = null;
      if (!mounted) return;
      unawaited(_resumePendingServerRuns());
    });
  }

  Future<void> _resumePendingServerRuns() async {
    if (!mounted || _resumingServerRuns || !_pendingServerRunResumeRequested) {
      return;
    }
    // Reading a stale provider can synchronously trigger its listener.
    _resumingServerRuns = true;
    var recoveryFailed = false;
    try {
      final hostedAgent = ref.read(hostedAgentServiceProvider);
      _pendingServerRunResumeRequested = false;
      if (hostedAgent == null) return;
      final sessions = ref.read(chatSessionsProvider.notifier);
      await sessions.retryPendingRunCancellations();
      recoveryFailed = await sessions.reconcileAmbiguousServerRuns(
        ownerUserId: hostedAgent.currentUserId,
        ownerDeviceId: hostedAgent.currentDeviceId,
      );
      final pending = await sessions.pendingServerMessages(
        ownerUserId: hostedAgent.currentUserId,
        ownerDeviceId: hostedAgent.currentDeviceId,
      );
      final factory = ref.read(hostedAgentFactoryProvider);
      if (factory == null) return;
      await Future.wait(
        pending.map((message) async {
          final runId = message.aiRunId;
          if (!mounted ||
              runId == null ||
              runId.trim().isEmpty ||
              _liveServerRunIds.contains(runId) ||
              _answerRunControls.values.any(
                (run) => run.messageId == message.id,
              )) {
            return;
          }
          try {
            await _resumeOneServerRun(
              message,
              runId: runId,
              hostedAgent: factory(),
            );
          } catch (_) {
            recoveryFailed = true;
          }
        }),
      );
      if (recoveryFailed) {
        _pendingServerRunResumeRequested = true;
        _schedulePendingServerRunResumeRetry();
      } else {
        _pendingServerRunResumeFailures = 0;
        _pendingServerRunResumeRetryTimer?.cancel();
        _pendingServerRunResumeRetryTimer = null;
      }
    } catch (error, stackTrace) {
      recoveryFailed = true;
      _pendingServerRunResumeRequested = true;
      _schedulePendingServerRunResumeRetry();
      developer.log(
        'failed to resume hosted chat runs',
        name: 'memora.chat',
        error: error,
        stackTrace: stackTrace,
      );
    } finally {
      _resumingServerRuns = false;
      if (mounted && _pendingServerRunResumeRequested && !recoveryFailed) {
        unawaited(_resumePendingServerRuns());
      }
    }
  }

  Future<void> _resumeOneServerRun(
    ChatMessageRecord message, {
    required String runId,
    required HostedAgentService hostedAgent,
  }) async {
    final sessions = ref.read(chatSessionsProvider.notifier);
    final buffer = StringBuffer(message.content);
    final toolLog = ChatToolLog(message.toolEvents);

    bool isStillCurrent() {
      return sessions.isPendingServerRun(messageId: message.id, runId: runId);
    }

    void onResumeEvent(HostedAgentEvent event) {
      if (!toolLog.record(event) || !isStillCurrent()) return;
      sessions.replaceMessageInMemory(
        message.copyWith(
          content: buffer.toString(),
          toolEvents: toolLog.encoded,
        ),
      );
    }

    try {
      await for (final delta in hostedAgent.resumeStream(
        runId,
        afterEventSeq: message.aiRunEventSeq ?? 0,
        onEvent: onResumeEvent,
      )) {
        if (!isStillCurrent()) return;
        if (delta.isEmpty) continue;
        if (hostedAgent.lastChunkIsFullAnswer) buffer.clear();
        buffer.write(delta);
        await sessions.updateMessage(
          message.copyWith(
            content: buffer.toString(),
            toolEvents: toolLog.encoded,
            status: ChatMessageStatus.sending,
            aiRunEventSeq: hostedAgent.lastEventSeq,
            webUrls: hostedAgent.lastWebUrls,
          ),
        );
      }

      if (!isStillCurrent()) return;
      final answer = buffer.toString().trim();
      final s = ref.read(stringsProvider);
      if (hostedAgent.lastRunStatus == 'failed' ||
          hostedAgent.lastRunStatus == 'cancelled') {
        final friendly = localizedAiErrorMessage(
          s,
          hostedAgent.lastError ?? 'Hosted Agent failed.',
        );
        await sessions.updateMessage(
          message.copyWith(
            content: answer.isEmpty ? friendly : '$answer\n\n$friendly',
            toolEvents: toolLog.encoded,
            status: ChatMessageStatus.failed,
            errorCode: hostedAgent.lastRunStatus == 'cancelled'
                ? 'hosted_run_cancelled'
                : 'hosted_run_failed',
            aiRunEventSeq: hostedAgent.lastEventSeq,
          ),
        );
        return;
      }
      if (answer.isEmpty) {
        final error = localizedAiErrorMessage(
          s,
          hostedAgent.lastError ?? 'Hosted Agent returned an empty answer.',
        );
        await sessions.updateMessage(
          message.copyWith(
            content: error,
            toolEvents: toolLog.encoded,
            status: ChatMessageStatus.failed,
            errorCode: 'hosted_run_failed',
            aiRunEventSeq: hostedAgent.lastEventSeq,
          ),
        );
        return;
      }
      final citedWebUrls = extractValidWebCitations(
        response: answer,
        urls: hostedAgent.lastWebUrls,
      );
      var citedArticles = const <String, String?>{};
      final session = ref.read(currentSessionProvider);
      if (message.usesDeviceClientTools &&
          session != null &&
          session.user.id == message.aiRunOwnerUserId &&
          session.device.id == message.aiRunOwnerDeviceId) {
        // Await the repository itself rather than interpreting a loading
        // articles provider as an empty vault. If hydration fails, the outer
        // recovery catch deliberately leaves this durable run pending and the
        // run-scoped refs intact for a later retry/restart.
        final articleRepository = await ref.read(
          articleRepositoryProvider.future,
        );
        citedArticles = await ref
            .read(agentClientToolStoreProvider)
            .resolveCitedArticles(
              binding: AgentToolRunBinding(
                ownerUserId: session.user.id,
                ownerDeviceId: session.device.id,
                runId: runId,
              ),
              answer: answer,
              cloudReferences: message.cloudLibrary
                  ? {
                      for (final s in hostedAgent.lastLocalSources)
                        if (s.articleId != null) s.articleRef: s.articleId!,
                    }
                  : const {},
              localSources: hostedAgent.lastLocalSources
                  .map(
                    (source) => (id: source.id, articleRef: source.articleRef),
                  )
                  .toList(growable: false),
              getArticle: articleRepository.getById,
            );
      }
      final privateEvidenceUsed = await _persistCompletedTurnPrivateEvidence(
        assistantMessage: message,
        serverPrivateEvidence: hostedAgent.lastPrivateEvidenceUsed,
      );
      if (!isStillCurrent()) return;
      final citedArticleIds = citedArticles.keys.toList(growable: false);
      await sessions.updateMessage(
        message.copyWith(
          content: answer,
          recall: message.recall?.withCitations(
            citedArticles.values.whereType<String>(),
          ),
          toolEvents: toolLog.encoded,
          cloudReview: message.cloudLibrary && hostedAgent.lastCloudReview,
          status: ChatMessageStatus.completed,
          articleIds: citedArticleIds,
          webUrls: citedWebUrls,
          method: citedArticleIds.isNotEmpty && citedWebUrls.isNotEmpty
              ? 'hybrid'
              : citedArticleIds.isNotEmpty
              ? 'local'
              : citedWebUrls.isNotEmpty
              ? 'web'
              : message.method,
          aiRunEventSeq: hostedAgent.lastEventSeq,
          privateEvidenceUsed: privateEvidenceUsed,
        ),
      );
    } on HostedAgentResumeException catch (error, stackTrace) {
      developer.log(
        'hosted chat run resume failed',
        name: 'memora.chat',
        error: error,
        stackTrace: stackTrace,
      );
      if (!isStillCurrent()) return;
      if (error.retryable) rethrow;
      final friendly = localizedAiErrorMessage(
        ref.read(stringsProvider),
        error,
      );
      await sessions.updateMessage(
        message.copyWith(
          content: buffer.isEmpty
              ? friendly
              : '${buffer.toString()}\n\n$friendly',
          status: ChatMessageStatus.failed,
          toolEvents: toolLog.encoded,
          errorCode: error.statusCode == 404
              ? 'hosted_run_not_found'
              : 'hosted_run_failed',
          aiRunEventSeq: hostedAgent.lastEventSeq,
        ),
      );
    } catch (error, stackTrace) {
      // Local persistence failures and unexpected client errors are not
      // evidence that the durable server run failed. Keep the persisted run
      // pending and let the outer bounded backoff retry it.
      developer.log(
        'hosted chat run persistence/recovery failed',
        name: 'memora.chat',
        error: error,
        stackTrace: stackTrace,
      );
      rethrow;
    }
  }

  Future<bool> _persistCompletedTurnPrivateEvidence({
    required ChatMessageRecord assistantMessage,
    ChatMessageRecord? userMessage,
    required bool serverPrivateEvidence,
  }) async {
    final sessions = ref.read(chatSessionsProvider.notifier);
    final messages = await sessions.messagesForThread(
      assistantMessage.threadId,
    );
    var assistantIndex = messages.indexWhere(
      (message) => message.id == assistantMessage.id,
    );
    ChatMessageRecord? sourceUser;
    if (userMessage != null &&
        userMessage.threadId == assistantMessage.threadId) {
      for (final message in messages) {
        if (message.id == userMessage.id) {
          sourceUser = message;
          break;
        }
      }
      if (sourceUser?.content != userMessage.content) return true;
    }
    if (sourceUser == null && assistantIndex >= 0) {
      for (var index = assistantIndex - 1; index >= 0; index--) {
        if (messages[index].role == ChatMessageRole.user) {
          sourceUser = messages[index];
          break;
        }
      }
    }
    var inheritedPrivateEvidence = false;
    if (assistantIndex < 0) assistantIndex = messages.length;
    for (var index = 0; index < assistantIndex; index++) {
      final message = messages[index];
      if (message.status == ChatMessageStatus.completed &&
          _chatMessageUsedPrivateEvidence(message)) {
        inheritedPrivateEvidence = true;
        break;
      }
    }
    final pairPrivateEvidence =
        serverPrivateEvidence ||
        inheritedPrivateEvidence ||
        (sourceUser != null && _chatMessageUsedPrivateEvidence(sourceUser)) ||
        _chatMessageUsedPrivateEvidence(assistantMessage);
    if (pairPrivateEvidence &&
        sourceUser != null &&
        !sourceUser.privateEvidenceUsed) {
      await sessions.updateMessage(
        sourceUser.copyWith(privateEvidenceUsed: true),
      );
    }
    return pairPrivateEvidence;
  }

  ChatMessageRecord? _findMessage(List<ChatMessageRecord> messages, String id) {
    for (final message in messages) {
      if (message.id == id) return message;
    }
    return null;
  }

  void _handleRunFailure({
    required ChatMessageRecord? pending,
    required Object error,
    required StackTrace stackTrace,
    required int runId,
  }) {
    if (!mounted || _answerRunControls[runId]?.cancelRequested != false) return;
    developer.log(
      'chat answer run failed outside the normal RAG error path',
      name: 'memora.chat',
      error: error,
      stackTrace: stackTrace,
    );
    final s = ref.read(stringsProvider);
    final friendlyMessage = localizedAiErrorMessage(s, error);
    if (pending != null) {
      ref
          .read(chatSessionsProvider.notifier)
          .replaceMessageInMemory(
            pending.copyWith(
              content: friendlyMessage,
              status: ChatMessageStatus.failed,
              errorCode: 'local_persistence_error',
            ),
          );
    }
    if (mounted) {
      showAppSnackBar(context, message: friendlyMessage);
    }
  }

  Future<void> _stopGeneration() async {
    final control = _visibleRun;
    if (control == null) {
      final pending = _pendingServerMessage;
      if (pending == null) return;
      final sessions = ref.read(chatSessionsProvider.notifier);
      await sessions.markRunCancellationRequested(
        messageId: pending.id,
        expectedRequestKey: pending.aiRunRequestKey,
      );
      await ref
          .read(agentClientToolLifecycleProvider)
          .revokeRun(pending.aiRunId!);
      await sessions.requestServerRunCancellation(
        messageId: pending.id,
        expectedRequestKey: pending.aiRunRequestKey,
        runId: pending.aiRunId!,
      );
      return;
    }
    setState(() => control.cancelRequested = true);
    control.observer?.cancelPendingCreate();

    final messageId = control.messageId;
    if (messageId == null) return;
    final sessions = ref.read(chatSessionsProvider.notifier);
    await sessions.markRunCancellationRequested(
      messageId: messageId,
      expectedRequestKey: control.requestKey,
    );
    final serverRunId = control.serverRunId;
    if (serverRunId != null) {
      await ref.read(agentClientToolLifecycleProvider).revokeRun(serverRunId);
      await sessions.requestServerRunCancellation(
        messageId: messageId,
        expectedRequestKey: control.requestKey,
        runId: serverRunId,
      );
    } else if (!control.agentRequestStarted || !control.durableRunExpected) {
      await sessions.completeUncreatedRunCancellation(
        messageId: messageId,
        expectedRequestKey: control.requestKey,
      );
    }
  }

  Future<void> _finishUnstartedCancellation(
    _AnswerRunControl control,
    ChatSessionsNotifier sessions,
  ) async {
    final messageId = control.messageId;
    if (messageId == null) return;
    await sessions.markRunCancellationRequested(
      messageId: messageId,
      expectedRequestKey: control.requestKey,
    );
    final serverRunId = control.serverRunId;
    if (serverRunId != null) {
      await sessions.requestServerRunCancellation(
        messageId: messageId,
        expectedRequestKey: control.requestKey,
        runId: serverRunId,
      );
      return;
    }
    if (control.durableRunExpected && control.agentRequestStarted) {
      // The create transport ended without proving whether the backend
      // committed the stable key. Keep `hosted_cancel_requested`; startup or
      // lifecycle reconciliation will GET by key and either cancel the found
      // run or complete Stop after repeated 404s.
      return;
    }
    await sessions.completeUncreatedRunCancellation(
      messageId: messageId,
      expectedRequestKey: control.requestKey,
    );
  }

  void _finishLoading(int runId) {
    _answerRunControls.remove(runId);
    if (mounted) {
      setState(() {});
      _schedulePendingServerRunResume();
    }
  }

  // Streaming replies and viewport changes can resize the list without scrolling.
  bool _onListNotification(Notification notification) {
    final metrics = switch (notification) {
      ScrollNotification(depth: 0, :final metrics) => metrics,
      ScrollMetricsNotification(depth: 0, :final metrics) => metrics,
      _ => null,
    };
    if (metrics == null || metrics.axis != Axis.vertical) return false;
    final show =
        metrics.maxScrollExtent > metrics.minScrollExtent &&
        metrics.extentAfter > 1;
    if (show != _showJumpToBottom) {
      setState(() => _showJumpToBottom = show);
    }
    return false;
  }

  /// User-triggered scroll to the latest message (jump-to-bottom button).
  void _dismissInputFocus() {
    if (_inputFocusNode.hasFocus) {
      _toolsParkingFocusNode.requestFocus();
    } else {
      FocusScope.of(context).unfocus();
    }
  }

  void _jumpToBottom() {
    if (!_scrollController.hasClients) return;
    _dismissInputFocus();
    _scrollController.animateTo(
      _scrollController.position.maxScrollExtent,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  Rect? _anchorRectFor(GlobalKey anchorKey, NavigatorState navigator) {
    final box = anchorKey.currentContext?.findRenderObject() as RenderBox?;
    final overlayBox =
        navigator.overlay?.context.findRenderObject() as RenderBox?;
    if (box == null || overlayBox == null || !box.attached) return null;
    return box.localToGlobal(Offset.zero, ancestor: overlayBox) & box.size;
  }

  Future<void> _showChatTools() async {
    final restoreInputFocus = _inputFocusNode.hasFocus;
    if (!restoreInputFocus) {
      FocusScope.of(context).unfocus();
    }
    if (ref.read(hostedAiEnabledProvider) &&
        ref.read(hostedAgentServiceProvider) == null) {
      unawaited(_refreshHostedCapabilities(forceNetwork: true));
    }
    final navigator = Navigator.of(context, rootNavigator: true);
    final localizations = MaterialLocalizations.of(context);
    final anchorRect = _anchorRectFor(_toolsAnchorKey, navigator);
    final route = GlassMenuRoute<_ChatToolAction>(
      anchorRect: anchorRect,
      side: GlassMenuSide.top,
      align: GlassMenuAlign.start,
      sideOffset: 10,
      minWidth: 144,
      maxWidth: 176,
      capturedThemes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      barrierLabel: localizations.scrimLabel,
      requestFocus: false,
      builder: (_) => Consumer(
        builder: (context, sheetRef, _) {
          final s = sheetRef.watch(stringsProvider);
          final hostedAgent = sheetRef.watch(hostedAgentServiceProvider);

          return ChatToolsSheet(
            s: s,
            onAddImage: () => Navigator.of(context).pop(_ChatToolAction.image),
            onAddFile: () => Navigator.of(context).pop(_ChatToolAction.file),
            onOpenSkills: hostedAgent == null
                ? null
                : () => Navigator.of(context).pop(_ChatToolAction.skill),
          );
        },
      ),
    );
    final action = await navigator.push(route);
    await route.completed;
    if (!mounted) return;
    switch (action) {
      case _ChatToolAction.image:
        await _pickImageAttachments();
        break;
      case _ChatToolAction.file:
        await _pickFileAttachments();
        break;
      case _ChatToolAction.skill:
        await _showChatSkills();
        break;
      case null:
        break;
    }
    if (mounted && restoreInputFocus && !_inputFocusNode.hasFocus) {
      _inputFocusNode.requestFocus();
    }
  }

  Future<void> _showChatSkills() async {
    final hostedAgent = ref.read(hostedAgentServiceProvider);
    if (hostedAgent == null) {
      showAppSnackBar(
        context,
        message: ref.read(stringsProvider).chatSkillsUnavailable,
      );
      return;
    }
    if (!identical(_cachedSkillCatalogService, hostedAgent)) {
      _cachedSkillCatalog = null;
      _cachedSkillCatalogService = hostedAgent;
    }
    if (_inputFocusNode.hasFocus ||
        MediaQuery.viewInsetsOf(context).bottom > 0) {
      _dismissInputFocus();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      if (!mounted) return;
    }
    final navigator = Navigator.of(context, rootNavigator: true);
    final localizations = MaterialLocalizations.of(context);
    final sheetRoute = ModalBottomSheetRoute<HostedAgentSkill>(
      capturedThemes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierLabel: localizations.scrimLabel,
      barrierOnTapHint: localizations.scrimOnTapHint(
        localizations.bottomSheetLabel,
      ),
      builder: (context) => ChatSkillsSheet(
        s: ref.read(stringsProvider),
        initialCatalog: _cachedSkillCatalog,
        loadCatalog: () async {
          final catalog = await hostedAgent.fetchSkillCatalog();
          if (mounted && identical(_cachedSkillCatalogService, hostedAgent)) {
            _cachedSkillCatalog = catalog;
          }
          return catalog;
        },
      ),
    );
    final selected = await navigator.push(sheetRoute);
    await sheetRoute.completed;
    if (!mounted || selected == null) return;
    _controller.value = insertSkillMention(_controller.value, selected.name);
    _inputFocusNode.requestFocus();
  }

  void _showChatSettings() {
    final settings = ref.read(settingsProvider).valueOrNull;
    if (settings == null) return;
    _dismissInputFocus();
    if (ref.read(hostedAiEnabledProvider) &&
        ref.read(hostedAgentServiceProvider) == null) {
      unawaited(_refreshHostedCapabilities(forceNetwork: true));
    }

    final navigator = Navigator.of(context, rootNavigator: true);
    final localizations = MaterialLocalizations.of(context);
    final anchorRect = _anchorRectFor(_settingsAnchorKey, navigator);
    navigator.push(
      GlassMenuRoute<void>(
        anchorRect: anchorRect,
        side: GlassMenuSide.bottom,
        align: GlassMenuAlign.end,
        sideOffset: 8,
        minWidth: 236,
        maxWidth: 296,
        capturedThemes: InheritedTheme.capture(
          from: context,
          to: navigator.context,
        ),
        barrierLabel: localizations.scrimLabel,
        requestFocus: false,
        builder: (_) => Consumer(
          builder: (context, sheetRef, _) {
            final s = sheetRef.watch(stringsProvider);
            final liveSettings =
                sheetRef.watch(settingsProvider).valueOrNull ?? settings;
            final hosted = sheetRef.watch(hostedAiEnabledProvider);
            final isLoading =
                hosted &&
                sheetRef.watch(hostedAiCapabilitiesProvider).isLoading;
            return ChatSettingsSheet(
              s: s,
              answerLength: liveSettings.chatAnswerLengthIndex,
              knowledgeSource: liveSettings.chatKnowledgeSourceIndex,
              webSearchEnabled: sheetRef.watch(chatWebSearchEnabledProvider),
              webSearchAvailable: sheetRef.watch(webSearchConfiguredProvider),
              webSearchLoading: isLoading,
              webSearchUnavailableMessage: hosted
                  ? (isLoading
                        ? s.chatHostedToolsLoading
                        : s.chatHostedToolsUnavailable)
                  : null,
              onToggleWebSearch: (enabled) =>
                  sheetRef.read(chatWebSearchEnabledProvider.notifier).state =
                      enabled,
              onChanged: (answerLength, knowledgeSource) => sheetRef
                  .read(settingsProvider.notifier)
                  .setChatPreferences(
                    answerLength: answerLength,
                    knowledgeSource: knowledgeSource,
                  ),
            );
          },
        ),
      ),
    );
  }

  void _onFeedback(String messageId, String? logId, int feedback) {
    final record = ref
        .read(chatSessionsProvider)
        .valueOrNull
        ?.messages
        .where((message) => message.id == messageId)
        .firstOrNull;
    unawaited(
      ref
          .read(chatSessionsProvider.notifier)
          .updateFeedback(messageId, feedback),
    );
    if (logId != null) {
      unawaited(
        ref.read(retrievalLogServiceProvider).updateFeedback(logId, feedback),
      );
    }
    if (record != null) {
      unawaited(
        ref
            .read(conversationFeedbackServiceProvider)
            .submit(
              messageId: record.id,
              threadId: record.threadId,
              feedback: feedback,
              retrievalLogId: record.logId ?? logId,
              method: record.method,
              isNoResult: record.isNoResult,
            ),
      );
    }
  }

  void _onCitationClick(String? logId, String articleId) {
    if (logId == null) return;
    ref.read(retrievalLogServiceProvider).recordCitationClick(logId, articleId);
  }

  /// Save the answer as note text, retaining the message URI for deduplication.
  /// This capture has no external source to summarize.
  Future<void> _saveAnswerToMemory(ChatMessage message) async {
    final s = ref.read(stringsProvider);
    final text = message.text.trim();
    if (text.isEmpty) {
      showAppSnackBar(context, message: s.saveAnswerNoContent);
      return;
    }

    final articles = ref.read(articlesProvider).valueOrNull ?? [];
    if (articles.any((a) => a.url == _chatMemoryUrl(message.id))) {
      showAppSnackBar(context, message: s.saveAnswerExists);
      return;
    }

    try {
      final id = const Uuid().v4();
      final title = message.query == null || message.query!.trim().isEmpty
          ? s.appTitle
          : message.query!.trim();
      final article = Article(
        id: id,
        url: _chatMemoryUrl(message.id),
        title: _truncateTitle(title),
        source: SourcePlatform.local,
        notes: text,
      );
      await ref.read(articlesProvider.notifier).add(article);
      if (mounted) {
        showAppSnackBar(context, message: s.saveAnswerSuccess);
      }
    } catch (e, st) {
      developer.log(
        'save answer failed: $e',
        name: 'memora.chat',
        error: e,
        stackTrace: st,
      );
      if (mounted) {
        showAppSnackBar(context, message: '${s.saveAnswerFailed}: $e');
      }
    }
  }

  String _chatMemoryUrl(String messageId) => 'memora://chat/$messageId';

  String _truncateTitle(String title) {
    return title.length > 60 ? title.substring(0, 60) : title;
  }

  void _switchComposer(String? previous, String? next) {
    if (_editingMessage != null) {
      _cancelEditingUserMessage();
    }
    _selectedUserMessageId = null;
    if (previous != null) {
      _savedDrafts[previous] = (
        _controller.value,
        List.of(_attachmentDrafts),
        ref.read(chatWebSearchEnabledProvider),
      );
    } else if (_attachmentDrafts.isNotEmpty) {
      unawaited(
        ref
            .read(chatAttachmentServiceProvider)
            .discardDrafts(List.of(_attachmentDrafts)),
      );
    }
    _blankRevision++;
    final draft = _savedDrafts.remove(next);
    _attachmentDrafts
      ..clear()
      ..addAll(draft?.$2 ?? const []);
    _controller.value = draft?.$1 ?? TextEditingValue.empty;
    ref.read(chatWebSearchEnabledProvider.notifier).state = draft?.$3 ?? false;
  }

  Future<void> _startNewThread() async {
    if (ref.read(chatSessionsProvider).valueOrNull?.activeThreadId == null) {
      _switchComposer(null, null);
    }
    await ref.read(chatSessionsProvider.notifier).startNewThread();
  }

  Future<void> _selectThread(String threadId) async {
    if (!mounted) return;
    // Set the target without rebuilding the current conversation. The
    // provider update below mounts the selected thread with an entry tween;
    // ordinary startup hydration and streaming updates remain static.
    _historyTransitionThreadId = threadId;
    await ref.read(chatSessionsProvider.notifier).selectThread(threadId);
  }

  Future<void> _deleteThread(String threadId) async {
    if (_editingMessage?.threadId == threadId) {
      _cancelEditingUserMessage(restoreComposer: false);
    }
    if (_selectedUserMessageId != null) {
      setState(() => _selectedUserMessageId = null);
    }
    final controls = _answerRunControls.values
        .where((control) => control.threadId == threadId)
        .toList(growable: false);
    for (final control in controls) {
      control.cancelRequested = true;
      control.observer?.cancelPendingCreate();
    }
    final sessions = ref.read(chatSessionsProvider.notifier);
    // Persist Stop intent before the repository deletion. If onRunCreated won
    // first, deleteThread captures its run id in the tombstone; if deletion
    // wins, the callback's atomic attach fails and queues the late id there.
    for (final control in controls) {
      final messageId = control.messageId;
      if (messageId == null) continue;
      await sessions.markRunCancellationRequested(
        messageId: messageId,
        expectedRequestKey: control.requestKey,
      );
    }
    await sessions.deleteThread(
      threadId,
      ownerUserId: ref.read(hostedAgentServiceProvider)?.currentUserId,
    );
    final draft = _savedDrafts.remove(threadId);
    if (draft != null) {
      await ref.read(chatAttachmentServiceProvider).discardDrafts(draft.$2);
    }
    // Only after the deletion tombstone is durable may local tool receipts be
    // erased. A crash at any earlier await leaves an explicit cancel intent;
    // a crash after deletion leaves the tombstone as the recovery authority.
    for (final control in controls) {
      final serverRunId = control.serverRunId;
      if (serverRunId != null) {
        await ref.read(agentClientToolLifecycleProvider).revokeRun(serverRunId);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(recallPreferencesProvider.select((prefs) => prefs?.owner));
    ref.listen<HostedAgentService?>(hostedAgentServiceProvider, (
      previous,
      next,
    ) {
      if (next != null && !identical(previous, next)) {
        _schedulePendingServerRunResume();
      }
    });
    ref.listen<AsyncValue<ChatSessionState>>(chatSessionsProvider, (
      previous,
      next,
    ) {
      final before = previous?.valueOrNull;
      final after = next.valueOrNull;
      if (before != null &&
          after != null &&
          before.activeThreadId != after.activeThreadId) {
        _showJumpToBottom = false;
        // The first send assigns a durable id to this same composer.
        final created =
            before.activeThreadId == null &&
            after.activeThreadId != null &&
            !before.threads.any((thread) => thread.id == after.activeThreadId);
        if (!created) {
          _switchComposer(before.activeThreadId, after.activeThreadId);
        }
      }
      if (next.hasValue && previous?.hasValue != true) {
        _schedulePendingServerRunResume();
      }
    });
    final articles = ref.watch(articlesProvider).valueOrNull ?? [];
    final articlesById = {for (final article in articles) article.id: article};
    final hasKnowledge = articles.any((a) => a.hasPublishedMemory);
    final s = ref.watch(stringsProvider);
    final chatAsync = ref.watch(chatSessionsProvider);
    final chatState = chatAsync.valueOrNull;
    final messages = chatState?.messages ?? const <ChatMessageRecord>[];
    final chatUnavailable = chatAsync.hasError || chatAsync.isLoading;
    // Browsing tools and chat history is safe while an answer is in flight:
    // the pending record is persisted by id, so switching views does not
    // cancel or overwrite the active run.
    final drawerEnabled = chatState != null;
    final brightness = Theme.of(context).brightness;
    final topInset = MediaQuery.paddingOf(context).top;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final composerRestingBottom = bottomInset > 0 ? bottomInset + 4.0 : 8.0;

    return Focus(
      focusNode: _toolsParkingFocusNode,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: brightness == Brightness.dark
            ? SystemUiOverlayStyle.light
            : SystemUiOverlayStyle.dark,
        child: _HistoryLayer(
          controllerKey: _historyKey,
          drawer: chatState == null
              ? null
              : ChatHistoryDrawer(
                  threads: chatState.threads,
                  activeThreadId: chatState.activeThreadId,
                  s: s,
                  enabled: drawerEnabled,
                  onNewThread: _startNewThread,
                  onSelectThread: _selectThread,
                  onDeleteThread: _deleteThread,
                  onRenameThread: ref
                      .read(chatSessionsProvider.notifier)
                      .renameThread,
                  onSetThreadPinned: ref
                      .read(chatSessionsProvider.notifier)
                      .setThreadPinned,
                ),
          body: GlassBackdropGroup(
            child: Stack(
              fit: StackFit.expand,
              children: [
                GlassBackdropSource(
                  repaintToken: Object.hash(
                    chatState?.activeThreadId,
                    messages.length,
                    _loading,
                  ),
                  child: chatAsync.isLoading
                      ? const Center(child: CircularProgressIndicator())
                      : chatAsync.hasError
                      ? Center(child: Text(s.failedToLoad))
                      : messages.isEmpty
                      ? Padding(
                          padding: EdgeInsets.only(
                            bottom: composerRestingBottom + 56,
                          ),
                          child: ChatEmptyState(
                            hasKnowledge: hasKnowledge,
                            s: s,
                          ),
                        )
                      : TweenAnimationBuilder<double>(
                          key: ValueKey(
                            'chat-conversation-transition-${chatState!.activeThreadId}',
                          ),
                          tween: Tween(
                            begin:
                                chatState.activeThreadId ==
                                    _historyTransitionThreadId
                                ? 0
                                : 1,
                            end: 1,
                          ),
                          duration: const Duration(milliseconds: 320),
                          curve: Curves.easeOutCubic,
                          builder: (context, value, child) => Opacity(
                            key: ValueKey(
                              'chat-conversation-opacity-${chatState.activeThreadId}',
                            ),
                            opacity: value,
                            child: Transform.translate(
                              offset: Offset(0, 12 * (1 - value)),
                              child: child,
                            ),
                          ),
                          child: GestureDetector(
                            behavior: HitTestBehavior.translucent,
                            onTap: _clearSelectedUserMessage,
                            child: NotificationListener<Notification>(
                              onNotification: _onListNotification,
                              child: ListView.builder(
                                key: const ValueKey('chat-message-list'),
                                controller: _scrollController,
                                // Keep a bounded amount of already-built
                                // rich message UI around the viewport. This
                                // avoids reparsing long Markdown answers
                                // during quick scrolling.
                                cacheExtent: 800,
                                // Reserve top clearance below the floating header
                                // buttons and bottom clearance above the floating
                                // composer + dock.
                                padding: EdgeInsets.fromLTRB(
                                  16,
                                  topInset + 68,
                                  16,
                                  composerRestingBottom + 74,
                                ),
                                itemCount: messages.length,
                                itemBuilder: (context, index) {
                                  final record = messages[index];
                                  final message = chatMessageForDisplay(
                                    record,
                                    articlesById,
                                  );
                                  final isUser =
                                      record.role == ChatMessageRole.user;
                                  final bubble = ChatBubble(
                                    key: ValueKey(
                                      'chat-message-reveal-${message.id}',
                                    ),
                                    message: message,
                                    articlesById: articlesById,
                                    onFeedback: (feedback) => _onFeedback(
                                      message.id,
                                      message.logId,
                                      feedback,
                                    ),
                                    onCitationClick: (articleId) =>
                                        _onCitationClick(
                                          message.logId,
                                          articleId,
                                        ),
                                    onSuggestionTap: _send,
                                    onRetry: _retry,
                                    onSave: _saveAnswerToMemory,
                                    onBrowseKnowledge: () {
                                      context.go(AppRoutes.knowledge);
                                    },
                                    showUserActions:
                                        isUser &&
                                        _selectedUserMessageId == message.id,
                                    isEditing:
                                        isUser &&
                                        _editingMessage?.id == message.id,
                                    onUserBubbleTap: isUser
                                        ? () => _toggleUserMessageActions(
                                            message.id,
                                          )
                                        : null,
                                    onCopyUserMessage: isUser
                                        ? () => _copyUserMessage(record)
                                        : null,
                                    onEditUserMessage:
                                        isUser && !_loading && !chatUnavailable
                                        ? () => _startEditingUserMessage(record)
                                        : null,
                                  );
                                  if ((record.cloudLibrary &&
                                          !record.cloudReview) ||
                                      !record.usesDeviceClientTools ||
                                      record.aiRunId == null ||
                                      record.status !=
                                          ChatMessageStatus.completed) {
                                    return bubble;
                                  }
                                  return ChatNoteCards(
                                    key: ValueKey(
                                      'note-turn-${record.aiRunId}',
                                    ),
                                    record: record,
                                    fallback: bubble,
                                  );
                                },
                              ),
                            ),
                          ),
                        ),
                ),
                // Floating bottom composer + jump-to-bottom button sit outside
                // GlassBackdropSource so keyboard translation runs purely on
                // the GPU compositor layer without relayouting the list or
                // triggering backdrop snapshot readbacks.
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: ChatInputBar(
                    controller: _controller,
                    loadSkills: ref
                        .watch(hostedAgentServiceProvider)
                        ?.fetchSkillCatalog,
                    focusNode: _inputFocusNode,
                    loading: _loading || chatUnavailable,
                    s: s,
                    attachments: _attachmentDrafts,
                    onRemoveAttachment: _removeAttachment,
                    onSend: () => _send(),
                    onStop: _loading
                        ? () => unawaited(_stopGeneration())
                        : null,
                    onOpenTools: _showChatTools,
                    toolsAnchorKey: _toolsAnchorKey,
                    topAccessory: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!chatUnavailable &&
                            messages.isNotEmpty &&
                            _showJumpToBottom)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: _ChatTopButton(
                              surfaceKey: const ValueKey('chat-jump-surface'),
                              buttonKey: const ValueKey('chat-jump-button'),
                              icon: Icons.arrow_downward_rounded,
                              tooltip: s.chatJumpToBottom,
                              onPressed: _jumpToBottom,
                            ),
                          ),
                        if (_editingMessage != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: _EditingMessageBanner(
                              s: s,
                              hasSubsequentMessages:
                                  chatState != null &&
                                  chatState.messages.isNotEmpty &&
                                  chatState.messages.last.id !=
                                      _editingMessage!.id,
                              preservedAttachmentCount:
                                  _editingMessage!.attachments.length,
                              onCancel: _cancelEditingUserMessage,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: topInset + 88,
                  child: _ChatTopFade(brightness: brightness),
                ),
                Positioned(
                  top: topInset + 8,
                  left: 0,
                  right: 0,
                  child: Padding(
                    // Match ChatInputBar so each top button shares a vertical
                    // centerline with the tool/send button below, including when
                    // the content row reaches its 760px desktop width cap.
                    padding: const EdgeInsets.only(left: 16, right: 8),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 760),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            _ChatTopButton(
                              surfaceKey: const ValueKey(
                                'chat-sidebar-surface',
                              ),
                              buttonKey: const ValueKey('chat-sidebar-button'),
                              icon: Icons.menu_rounded,
                              tooltip: s.chatHistory,
                              onPressed: drawerEnabled
                                  ? () => _historyKey.currentState?.open()
                                  : null,
                            ),
                            KeyedSubtree(
                              key: _settingsAnchorKey,
                              child: _ChatTopButton(
                                surfaceKey: const ValueKey(
                                  'chat-settings-surface',
                                ),
                                buttonKey: const ValueKey(
                                  'chat-settings-button',
                                ),
                                icon: Icons.tune_rounded,
                                tooltip: s.chatSettings,
                                onPressed: _showChatSettings,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _HistoryLayer extends Stack {
  _HistoryLayer({
    required GlobalKey<DrawerControllerState> controllerKey,
    required Widget? drawer,
    required Widget body,
  }) : super(
         fit: StackFit.expand,
         children: [
           // The outer shell handles the keyboard inset and hides navigation.
           Scaffold(resizeToAvoidBottomInset: false, body: body),
           if (drawer != null)
             DrawerController(
               key: controllerKey,
               alignment: DrawerAlignment.start,
               edgeDragWidth: double.infinity,
               dragStartBehavior: DragStartBehavior.down,
               child: drawer,
             ),
         ],
       );

  @override
  RenderStack createRenderObject(BuildContext context) =>
      _HistoryStack(fit: fit, textDirection: Directionality.of(context));
}

class _HistoryStack extends RenderStack {
  _HistoryStack({required super.fit, required super.textDirection});

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    // Both layers fill the stack. An open drawer and its scrim block hits.
    // When closed, its translucent listener should enter the gesture arena
    // after horizontal scrollables in code, formulas and attachments.
    final drawer = lastChild!;
    if (childCount == 1 ||
        drawer.hitTest(BoxHitTestResult(), position: position)) {
      return drawer.hitTest(result, position: position);
    }
    final hit = firstChild!.hitTest(result, position: position);
    drawer.hitTest(result, position: position);
    return hit;
  }
}

String _localizedAttachmentError(
  LocaleStrings s,
  Object error, {
  bool hostedImages = false,
}) {
  if (error is! ChatAttachmentException) {
    return localizedAiErrorMessage(s, error);
  }
  final message = switch (error.code) {
    'too_many' =>
      hostedImages ? s.chatAgentImageTooMany : s.chatAttachmentTooMany,
    'too_large' || 'total_too_large' =>
      hostedImages ? s.chatAgentImageTooLarge : s.chatAttachmentTooLarge,
    'unsupported_type' => s.chatAttachmentUnsupported,
    'chat_model_no_image_input' => s.chatImageUploadUnavailable,
    'chat_model_no_office_input' => s.chatAttachmentUnsupported,
    'hosted_file_limit' => s.chatHostedFileLimit,
    'pdf_no_text' => s.chatAttachmentPdfNoText,
    _ => s.chatAttachmentReadFailed,
  };
  final fileName = error.fileName?.trim() ?? '';
  return fileName.isEmpty ? message : '$message ($fileName)';
}

class _ChatTopFade extends StatelessWidget {
  final Brightness brightness;

  const _ChatTopFade({required this.brightness});

  @override
  Widget build(BuildContext context) {
    final color = brightness == Brightness.dark ? Colors.black : Colors.white;
    return IgnorePointer(
      child: DecoratedBox(
        key: const ValueKey('chat-top-fade'),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [color, color.withAlpha(242), color.withAlpha(0)],
            stops: const [0, 0.42, 1],
          ),
        ),
      ),
    );
  }
}

class _ChatTopButton extends StatelessWidget {
  final Key surfaceKey;
  final Key buttonKey;
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  const _ChatTopButton({
    required this.surfaceKey,
    required this.buttonKey,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return SizedBox.square(
      key: surfaceKey,
      dimension: 48,
      child: Center(
        child: GlassButton(
          key: buttonKey,
          iconOnly: true,
          dimension: 44,
          material: GlassMaterial.clear,
          foregroundColor: isDark
              ? const Color(0xFFF5F5F7)
              : const Color(0xFF10273F),
          tooltip: tooltip,
          onPressed: onPressed,
          child: Icon(icon, size: 22),
        ),
      ),
    );
  }
}

class _EditingMessageBanner extends StatelessWidget {
  final LocaleStrings s;
  final bool hasSubsequentMessages;
  final int preservedAttachmentCount;
  final VoidCallback onCancel;

  const _EditingMessageBanner({
    required this.s,
    required this.hasSubsequentMessages,
    required this.preservedAttachmentCount,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final zh = s.isChinese;
    final details = <String>[
      if (hasSubsequentMessages)
        zh ? '发送后将重新生成后续回复' : 'Replies after this will regenerate',
      if (preservedAttachmentCount > 0)
        zh
            ? '保留 $preservedAttachmentCount 个原附件'
            : 'Keeping $preservedAttachmentCount attachment${preservedAttachmentCount == 1 ? '' : 's'}',
    ];

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 760),
      child: Material(
        key: const ValueKey('chat-editing-banner'),
        color: dark
            ? const Color(0xFF1A222C).withValues(alpha: 0.94)
            : Colors.white.withValues(alpha: 0.94),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: dark
                ? Colors.white.withValues(alpha: 0.14)
                : theme.colorScheme.outline.withValues(alpha: 0.28),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
          child: Row(
            children: [
              Icon(
                Icons.edit_outlined,
                size: 16,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      zh ? '正在编辑消息' : 'Editing message',
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (details.isNotEmpty)
                      Text(
                        details.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 12,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                key: const ValueKey('chat-edit-cancel-button'),
                tooltip: s.cancel,
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: onCancel,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

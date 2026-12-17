import 'dart:async';
import 'package:hive/hive.dart';
import 'package:memora/data/models/ai_file_attachment_input.dart';
import 'package:memora/data/models/ai_image_input.dart';
import 'package:memora/data/models/ai_text_attachment_input.dart';
import 'package:memora/data/services/agent_client_tool_store.dart';
import 'package:memora/data/services/auth_service.dart';
import 'package:memora/data/services/hosted_ai_capabilities.dart';
import 'package:memora/data/services/note_editor.dart';
import 'package:memora/shared/providers/auth_provider.dart';
import 'package:memora/shared/providers/connectivity_provider.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:memora/data/models/chat_message_record.dart';
import 'package:memora/data/models/chat_thread.dart';
import 'package:memora/data/models/passage.dart';
import 'package:memora/data/models/settings.dart';
import 'package:memora/data/models/source_platform.dart';
import 'package:memora/data/repositories/article_repository.dart';
import 'package:memora/data/repositories/chat_repository.dart';
import 'package:memora/data/services/hosted_agent_service.dart';
import 'package:memora/data/services/hosted_ai_service.dart';
import 'package:memora/data/services/prompt_service.dart';
import 'package:memora/data/services/rag_conversation_service.dart';
import 'package:memora/data/services/retrieval_service.dart';
import 'package:memora/data/services/sync_mutation_service.dart';
import 'package:memora/data/services/sync_outbox_service.dart';
import 'package:memora/data/services/sync_shadow_service.dart';
import 'package:memora/features/chat/chat_screen.dart';
import 'package:memora/features/chat/chat_typing_indicator.dart';
import 'package:memora/features/chat/chat_working_indicator.dart';
import 'package:memora/shared/providers/chat_providers.dart';
import 'package:memora/shared/providers/pipeline_provider.dart';
import 'package:memora/shared/providers/settings_providers.dart';
import 'package:memora/shared/widgets/glass_toast.dart';
import 'package:memora/shared/providers/passage_providers.dart';
import 'package:memora/shared/providers/sync_providers.dart';
import 'package:memora/shared/widgets/glass_surface.dart';

/// Phase 3.4 widget tests for the Chat screen states.
///
/// `flutter test` runs widget callbacks in a fake-async zone where real Hive
/// file I/O never completes, so instead of seeding Hive we override the
/// repository with an in-memory fake and provide empty local settings. This
/// keeps the test deterministic without touching real Hive boxes.
void main() {
  Future<_InMemoryChatRepository> pumpChat(
    WidgetTester tester, {
    required List<Article> articles,
    List<ChatThread> threads = const [],
    List<ChatMessageRecord> messages = const [],
    AppSettings? settings,
    RagConversationService? conversation,
    bool failTerminalAssistantWrites = false,
    bool webSearchEnabled = false,
    Brightness brightness = Brightness.light,
    int languageIndex = 2,
  }) async {
    final chatRepository = _InMemoryChatRepository(
      threads,
      messages,
      failTerminalAssistantWrites: failTerminalAssistantWrites,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          // Never completes: keeps settings loading without touching Hive.
          hiveInitProvider.overrideWith((ref) => Completer<void>().future),
          languageIndexProvider.overrideWith((ref) => languageIndex),
          chatWebSearchEnabledProvider.overrideWith((ref) => webSearchEnabled),
          settingsProvider.overrideWith(
            (ref) => _TestSettingsNotifier(ref, settings),
          ),
          if (conversation != null)
            chatAiGatewayProvider.overrideWithValue(
              HostedAiService(
                getSession: () => null,
                refreshSession: () async => null,
                model: AppSettings.defaultHostedTextModel,
                purpose: HostedAiPurpose.chat,
              ),
            ),
          if (conversation != null)
            ragConversationFactoryProvider.overrideWithValue(
              (_) => conversation,
            ),
          // In-memory repository: no file I/O, safe inside fake-async.
          articleRepositoryProvider.overrideWith(
            (ref) async => _InMemoryArticleRepository(articles),
          ),
          chatRepositoryProvider.overrideWith((ref) async => chatRepository),
        ],
        child: MaterialApp(
          theme: ThemeData(brightness: brightness),
          home: const ChatScreen(),
        ),
      ),
    );
    // Resolve the repository future and rebuild.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    return chatRepository;
  }

  testWidgets(
    'ordinary chat offers note tools without a separate mode and reviews drafts',
    (tester) async {
      Hive.registerAdapter(ChatThreadAdapter());
      Hive.registerAdapter(ChatMessageRecordAdapter());
      await Hive.openBox<ChatThread>(
        HiveChatRepository.threadsBoxName,
        bytes: Uint8List(0),
      );
      await Hive.openBox<ChatMessageRecord>(
        HiveChatRepository.messagesBoxName,
        bytes: Uint8List(0),
      );
      await Hive.openBox<Map>(
        HiveChatRepository.deletionsBoxName,
        bytes: Uint8List(0),
      );
      await Hive.openBox<String>(NoteEditor.boxName, bytes: Uint8List(0));
      addTearDown(Hive.close);
      const session = AuthSession(
        accessToken: '',
        refreshToken: '',
        refreshTokenExpiresAt: null,
        user: AuthUser(
          id: 'local-user',
          email: '',
          displayName: null,
          status: 'active',
          plan: 'free',
          storageUsedBytes: '0',
        ),
        device: AuthDevice(
          id: 'local-device',
          userId: 'local-user',
          deviceName: '',
          platform: 'android',
          appVersion: null,
        ),
      );
      final cloudGate = StateProvider<bool>((ref) => false);
      final cloudTools = StateProvider<bool>((ref) => false);
      HostedAgentService? currentRun;
      final owners = await Hive.openBox('sync_state', bytes: Uint8List(0));
      await owners.put('local_vault_owner', session.user.id);
      const tools = HostedAgentClientToolsCapabilities(
        personalContextAvailable: true,
        combinedContextNoteTools: true,
        version: 1,
        models: [AppSettings.defaultHostedTextModel],
        tools: {'local_search', 'read_article'},
        noteEditorAvailable: true,
        combinedNoteTools: true,
        maxTotalCalls: 6,
        maxLocalSearchCalls: 4,
        maxReadArticleCalls: 4,
        maxResultBytes: 65536,
        leaseSeconds: 60,
        waitSeconds: 600,
        wallSeconds: 900,
        localSearch: HostedAgentLocalSearchLimits(
          maxResults: 5,
          maxSnippetsPerResult: 2,
          maxResultBytes: 16384,
          maxResultTokens: 1200,
        ),
        readArticle: HostedAgentClientToolResultLimits(
          maxResultBytes: 24576,
          maxResultTokens: 4000,
        ),
      );
      const capabilities = HostedAiCapabilities(
        chatModels: [AppSettings.defaultHostedTextModel],
        summaryModels: [],
        visionModels: [],
        agentAvailable: true,
        agentProtocolVersion: 4,
        agentClientTools: tools,
      );
      final contexts = <HostedPersonalContext?>[];
      final turns = <bool>[];
      final granted = <bool>[];
      final conversation = RagConversationService(
        agentClientToolsEnabled: true,
        retrieve: (query, articles) async => fail('use device tools'),
        complete:
            ({
              required String systemPrompt,
              required String userMessage,
              List<Map<String, String>> history = const [],
              double temperature = 0.3,
              int maxTokens = 800,
            }) async => fail('use v4'),
        hostedChatRunStream:
            ({
              required String question,
              required List<Map<String, dynamic>> history,
              required HostedChatKnowledgeMode knowledgeMode,
              required HostedChatLength length,
              required HostedChatLanguage language,
              required bool webSearch,
              required bool localKnowledge,
              bool noteEditing = false,
              List<String>? enabledSkills,
              HostedPersonalContext? personalContext,
              required List<AiTextAttachmentInput> attachments,
              required List<AiFileAttachmentInput> files,
              required List<AiImageInput> images,
              void Function(HostedAgentEvent event)? onEvent,
              FutureOr<void> Function(String runId)? onRunCreated,
              required String idempotencyKey,
            }) async* {
              contexts.add(personalContext);
              turns.add(noteEditing);
              final runId = 'test-run-${turns.length}';
              await onRunCreated!(runId);
              final editor = await NoteEditor.open(
                AgentToolRunBinding(
                  ownerUserId: session.user.id,
                  ownerDeviceId: session.device.id,
                  runId: runId,
                ),
              );
              granted.add(editor.enabled);
              if (noteEditing &&
                  localKnowledge &&
                  webSearch &&
                  question == '请新建研究笔记') {
                await editor.execute(
                  tool: 'propose_note',
                  callId: 'create-note',
                  args: {
                    'action': 'create',
                    'title': '第一条研究笔记',
                    'operations': [
                      {'type': 'set', 'field': 'text', 'text': '先核对样本区间。'},
                    ],
                  },
                  articles: [],
                  folders: [],
                  refs: AgentClientToolStore(),
                  allowAnnotations: false,
                  maxBytes: 24576,
                  maxTokens: 4000,
                );
                yield 'I shortened the title to keep the date visible.';
              } else {
                yield 'Ordinary reply';
              }
            },
        saveLog: (_) async {},
        promptService: _TestChatPromptService(),
      );
      final repository = HiveChatRepository();
      await repository.init();
      final vault = _InMemoryArticleRepository([]);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            hiveInitProvider.overrideWith((ref) => Completer<void>().future),
            languageIndexProvider.overrideWithValue(1),
            currentSessionProvider.overrideWithValue(session),
            cloudSyncEnabledProvider.overrideWith(
              (ref) => ref.watch(cloudGate),
            ),
            connectivityProvider.overrideWith((ref) => Stream.value(true)),
            embeddingServiceProvider.overrideWithValue(null),
            chatWebSearchEnabledProvider.overrideWith((ref) => true),
            settingsProvider.overrideWith(
              (ref) => _TestSettingsNotifier(
                ref,
                AppSettings(chatKnowledgeSourceIndex: 1),
              ),
            ),
            chatRepositoryProvider.overrideWith((ref) async => repository),
            articleRepositoryProvider.overrideWith((ref) async => vault),
            hostedAiCapabilitiesProvider.overrideWith(
              (ref) async => capabilities,
            ),
            hostedAgentClientToolsCapabilitiesProvider.overrideWith(
              (ref) => ref.watch(cloudTools)
                  ? HostedAgentClientToolsCapabilities(
                      version: 1,
                      models: [AppSettings.defaultHostedTextModel],
                      tools: {'local_search', 'read_article'},
                      longTermMemoryAvailable: true,
                      cloudAgentAvailable: true,
                      noteEditorAvailable: true,
                      combinedNoteTools: true,
                      personalContextAvailable: true,
                      combinedContextNoteTools: true,
                      maxTotalCalls: 6,
                      maxLocalSearchCalls: 4,
                      maxReadArticleCalls: 4,
                      maxResultBytes: 65536,
                      leaseSeconds: 60,
                      waitSeconds: 600,
                      wallSeconds: 900,
                      localSearch: tools.localSearch,
                      readArticle: tools.readArticle,
                    )
                  : ref
                        .watch(hostedAiCapabilitiesProvider)
                        .valueOrNull
                        ?.agentClientTools,
            ),
            hostedAgentFactoryProvider.overrideWithValue(
              () => currentRun = HostedAgentService(
                personalContextAvailable: true,
                combinedContextNoteTools: true,
                getSession: () => session,
                refreshSession: () async => null,
                model: AppSettings.defaultHostedTextModel,
              ),
            ),
            chatAiGatewayProvider.overrideWithValue(
              HostedAiService(
                getSession: () => session,
                refreshSession: () async => null,
                model: AppSettings.defaultHostedTextModel,
                purpose: HostedAiPurpose.chat,
              ),
            ),
            ragConversationFactoryProvider.overrideWithValue(
              (_) => conversation,
            ),
          ],
          child: const MaterialApp(home: ChatScreen()),
        ),
      );
      await tester.pumpAndSettle();
      // The production agent provider watches capabilities before sending.
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChatScreen)),
      );
      await container.read(hostedAiCapabilitiesProvider.future);
      await tester.enterText(find.byType(TextField), '请新建研究笔记');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();
      expect(turns, [true]);
      expect(granted, [true]);
      expect(find.text('确认创建'), findsOneWidget);
      expect(
        find.text('I shortened the title to keep the date visible.'),
        findsOneWidget,
      );
      expect(find.textContaining('本轮编辑笔记'), findsNothing);
      expect(vault.getAll(), isEmpty);
      await tester.ensureVisible(find.text('拒绝'));
      await tester.tap(find.text('拒绝'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(find.text('已拒绝 · 未写入'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '你可以编辑本地记忆吗？');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      expect(find.text('仅本轮允许'), findsNothing);
      expect(find.text('Ordinary reply'), findsOneWidget);
      expect(turns, [true, true]);
      expect(granted, [true, true]);
      expect(vault.getAll(), isEmpty);
      container.read(chatWebSearchEnabledProvider.notifier).state = false;
      await vault.add(
        Article(
          id: 'a',
          title: '陶瓷工艺',
          source: SourcePlatform.web,
          url: 'https://example.org/demo',
          summary: '瓷器',
          createdAt: DateTime(2024),
        ),
      );
      container.invalidate(articlesProvider);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '帮我修改陶瓷工艺的备注');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();
      expect(turns, [true, true, true]);
      expect(granted.last, isTrue);
      expect(contexts.last?.evidence?['lookup']?['title'], '陶瓷工艺');
      // Enabling the negotiated cloud route must skip local recall and
      // avoid granting the device editor any authority for the cloud run.
      await Hive.openBox<dynamic>('long_term_memory_v1', bytes: Uint8List(0));
      await Hive.openBox<dynamic>('sync_outbox', bytes: Uint8List(0));
      final state = container.read(syncStateProvider);
      await state.setInitialized(session.user.id, true, protocolVersion: 3);
      await state.markChatInitialized(session.user.id);
      container.read(cloudTools.notifier).state = true;
      // Manual sync is sufficient. A pending change for a different account
      // cannot influence this account's route.
      final outbox = container.read(syncOutboxProvider);
      await outbox.enqueue(
        SyncOutboxRecord.create(
          accountId: 'other-owner',
          collection: SyncCollections.articles,
          itemId: 'foreign',
          operation: SyncOperation.delete,
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '我平时骑自行车上班');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();
      expect(turns, hasLength(4));
      expect(granted.last, isFalse);
      expect(contexts.last, isNull);
      expect(currentRun?.cloudAgent?['library'], isTrue);
      final cloudAnswer = repository
          .getMessages(repository.getThreads().first.id)
          .last;
      expect(cloudAnswer.cloudLibrary, isTrue);
      expect(cloudAnswer.cloudAgent, isTrue);
      expect(cloudAnswer.recall, isNull);
      expect(currentRun?.cloudAgent?['answer_id'], cloudAnswer.id);
      container.read(cloudGate.notifier).state = true;
      await outbox.enqueue(
        SyncOutboxRecord.create(
          accountId: session.user.id,
          collection: SyncCollections.articles,
          itemId: 'a',
          operation: SyncOperation.upsert,
          payload: vault.getAll().first.toJson(),
        ),
      );
      await tester.enterText(find.byType(TextField), '帮我修改陶瓷笔记的标题');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();
      expect(currentRun?.cloudAgent?['library'], isFalse);
      expect(currentRun?.cloudAgent?['memory'], isTrue);
      expect(granted.last, isTrue);
      await owners.put('local_vault_owner', 'different-owner');
      await tester.enterText(find.byType(TextField), '陶瓷工艺该怎么学？');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();
      expect(turns, hasLength(5));
      final thread = repository.getThreads().single;
      final messages = repository.getMessages(thread.id);
      expect(
        messages
            .where((m) => m.role == ChatMessageRole.assistant)
            .first
            .privateEvidenceUsed,
        isTrue,
      );
      await tester.pumpWidget(const SizedBox());
      await repository.deleteThread(thread.id);
      expect(Hive.box<String>(NoteEditor.boxName).isEmpty, isTrue);
    },
  );

  testWidgets('empty knowledge base shows process-articles prompt', (
    tester,
  ) async {
    await pumpChat(tester, articles: []);

    expect(find.text('Explore your Memora'), findsOneWidget);
    expect(find.textContaining('Process some memories first'), findsOneWidget);
  });

  testWidgets('with knowledge available shows example prompts', (tester) async {
    await pumpChat(
      tester,
      articles: [
        Article(
          id: 'k1',
          url: 'https://example.com',
          title: 'AI Basics',
          source: SourcePlatform.web,
          summary: 'An intro to AI.',
          processingStatus: ProcessingStatus.completed,
        ),
      ],
    );

    expect(find.text('Explore your Memora'), findsOneWidget);
    expect(find.textContaining('Try:'), findsOneWidget);
  });

  testWidgets('asking without AI configured shows config message', (
    tester,
  ) async {
    await pumpChat(
      tester,
      articles: [
        Article(
          id: 'k1',
          url: 'https://example.com',
          title: 'AI Basics',
          source: SourcePlatform.web,
          summary: 'An intro to AI.',
          processingStatus: ProcessingStatus.completed,
        ),
      ],
    );

    await tester.enterText(find.byType(TextField), 'what is ai');
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pump(const Duration(milliseconds: 150));

    expect(
      find.textContaining('Please sign in to use Memora AI'),
      findsOneWidget,
    );
  });

  testWidgets(
    'knowledge base plus general can answer with an empty knowledge base',
    (tester) async {
      final conversation = RagConversationService(
        retrieve: (query, articles) async => const RetrievalResult(
          articles: [],
          method: RetrievalMethod.none,
          duration: Duration.zero,
        ),
        complete:
            ({
              required String systemPrompt,
              required String userMessage,
              List<Map<String, String>> history = const [],
              double temperature = 0.3,
              int maxTokens = 800,
            }) async => 'General answer',
        saveLog: (_) async {},
        promptService: _TestChatPromptService(),
      );
      await pumpChat(
        tester,
        articles: [],
        settings: AppSettings(
          chatAnswerLengthIndex: 1,
          chatKnowledgeSourceIndex: 1,
        ),
        conversation: conversation,
      );

      await tester.enterText(find.byType(TextField), 'What is an API?');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();

      expect(find.text('General answer'), findsOneWidget);
    },
  );

  testWidgets('renders streamed answer text before the stream completes', (
    tester,
  ) async {
    final streamController = StreamController<String>();
    final conversation = RagConversationService(
      retrieve: (query, articles) async => const RetrievalResult(
        articles: [],
        method: RetrievalMethod.none,
        duration: Duration.zero,
      ),
      complete:
          ({
            required String systemPrompt,
            required String userMessage,
            List<Map<String, String>> history = const [],
            double temperature = 0.3,
            int maxTokens = 800,
          }) async => fail('stream completion should be used'),
      completeStream:
          ({
            required String systemPrompt,
            required String userMessage,
            List<Map<String, String>> history = const [],
            double temperature = 0.3,
            int maxTokens = 800,
          }) => streamController.stream,
      saveLog: (_) async {},
      promptService: _TestChatPromptService(),
    );
    await pumpChat(
      tester,
      articles: [],
      settings: AppSettings(chatKnowledgeSourceIndex: 1),
      conversation: conversation,
    );

    await tester.enterText(find.byType(TextField), 'stream me');
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pump();

    streamController.add('First');
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('First'), findsOneWidget);
    expect(find.byType(ChatTypingIndicator), findsOneWidget);

    streamController.add(' second');
    streamController.close();
    await tester.pumpAndSettle();

    expect(find.textContaining('First second'), findsOneWidget);
    expect(find.byType(ChatTypingIndicator), findsNothing);
  });

  testWidgets('concurrent chats isolate drafts, answers and stop actions', (
    tester,
  ) async {
    final streams = <StreamController<String>>[];
    Stream<String> openStream() {
      final controller = StreamController<String>();
      streams.add(controller);
      return controller.stream;
    }

    final conversation = RagConversationService(
      retrieve: (query, articles) async => const RetrievalResult(
        articles: [],
        method: RetrievalMethod.none,
        duration: Duration.zero,
      ),
      complete:
          ({
            required String systemPrompt,
            required String userMessage,
            List<Map<String, String>> history = const [],
            double temperature = 0.3,
            int maxTokens = 800,
          }) async => fail('stream completion should be used'),
      completeStream:
          ({
            required String systemPrompt,
            required String userMessage,
            List<Map<String, String>> history = const [],
            double temperature = 0.3,
            int maxTokens = 800,
          }) => openStream(),
      saveLog: (_) async {},
      promptService: _TestChatPromptService(),
    );
    final repo = await pumpChat(
      tester,
      articles: [],
      settings: AppSettings(chatKnowledgeSourceIndex: 1),
      conversation: conversation,
    );

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ChatScreen)),
    );
    Future<void> send(String text) async {
      await tester.enterText(find.byType(TextField), text);
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
    }

    Future<void> navigate(String key) async {
      await tester.tap(find.byKey(const ValueKey('chat-sidebar-button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 350));
    }

    await send('alpha question');
    final first = repo.getThreads().single.id;
    await tester.enterText(find.byType(TextField), 'alpha draft');
    container.read(chatWebSearchEnabledProvider.notifier).state = true;
    await navigate('chat-new-thread-button');
    expect(find.text('alpha draft'), findsNothing);
    expect(container.read(chatWebSearchEnabledProvider), isFalse);
    await send('beta question');
    expect(streams, hasLength(2));
    final second = repo.getThreads().firstWhere((t) => t.id != first).id;
    await navigate('chat-thread-$first');
    expect(find.text('alpha draft'), findsOneWidget);
    expect(container.read(chatWebSearchEnabledProvider), isTrue);
    expect(repo.getMessages(first).last.status, ChatMessageStatus.sending);
    streams[1].add('beta answer');
    await streams[1].close();
    await tester.pump(const Duration(milliseconds: 400));
    expect(repo.getMessages(second).last.content, 'beta answer');
    expect(find.text('beta answer'), findsNothing);
    expect(find.byIcon(Icons.stop_rounded), findsOneWidget);
    await navigate('chat-new-thread-button');
    await send('gamma question');
    expect(streams, hasLength(3));
    await tester.tap(find.byIcon(Icons.stop_rounded));
    await tester.pump();
    streams[2].add('late cancelled answer');
    await streams[2].close();
    streams[0].add('alpha answer');
    await streams[0].close();
    await tester.pumpAndSettle();
    expect(repo.getMessages(first).last.content, 'alpha answer');
    expect(repo.getMessages(first).last.status, ChatMessageStatus.completed);
    expect(repo.getMessages(second).last.content, 'beta answer');
    expect(find.text('late cancelled answer'), findsNothing);
  });

  testWidgets('keeps tools and chat history available while answering', (
    tester,
  ) async {
    final streamController = StreamController<String>();
    final conversation = RagConversationService(
      retrieve: (query, articles) async => const RetrievalResult(
        articles: [],
        method: RetrievalMethod.none,
        duration: Duration.zero,
      ),
      complete:
          ({
            required String systemPrompt,
            required String userMessage,
            List<Map<String, String>> history = const [],
            double temperature = 0.3,
            int maxTokens = 800,
          }) async => fail('stream completion should be used'),
      completeStream:
          ({
            required String systemPrompt,
            required String userMessage,
            List<Map<String, String>> history = const [],
            double temperature = 0.3,
            int maxTokens = 800,
          }) => streamController.stream,
      saveLog: (_) async {},
      promptService: _TestChatPromptService(),
    );
    await pumpChat(
      tester,
      articles: [],
      settings: AppSettings(chatKnowledgeSourceIndex: 1),
      conversation: conversation,
    );

    await tester.enterText(find.byType(TextField), 'keep navigating');
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pump();
    expect(find.textContaining('Thinking'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('chat-tools-button')));
    await tester.pump();
    expect(find.text('Tools'), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-tools-note-button')), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.byKey(const ValueKey('chat-sidebar-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Chat History'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('chat-sidebar-close-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await streamController.close();
    await tester.pumpAndSettle();
  });

  testWidgets(
    'thinking ripples through a phrase and yields to the first answer token',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 3200);
      tester.view.devicePixelRatio = 3.75;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final streamController = StreamController<String>();
      final conversation = RagConversationService(
        retrieve: (query, articles) async => const RetrievalResult(
          articles: [],
          method: RetrievalMethod.none,
          duration: Duration.zero,
        ),
        complete:
            ({
              required String systemPrompt,
              required String userMessage,
              List<Map<String, String>> history = const [],
              double temperature = 0.3,
              int maxTokens = 800,
            }) async => fail('stream completion should be used'),
        completeStream:
            ({
              required String systemPrompt,
              required String userMessage,
              List<Map<String, String>> history = const [],
              double temperature = 0.3,
              int maxTokens = 800,
            }) => streamController.stream,
        saveLog: (_) async {},
        promptService: _TestChatPromptService(),
      );
      await pumpChat(
        tester,
        articles: [],
        languageIndex: 1,
        settings: AppSettings(chatKnowledgeSourceIndex: 1),
        conversation: conversation,
      );

      await tester.enterText(find.byType(TextField), '测试动画');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pump();

      final working = find.byType(ChatWorkingIndicator);
      expect(working, findsOneWidget);
      expect(tester.getTopLeft(working).dx, 16);
      expect(
        find.descendant(
          of: working,
          matching: find.byType(CircularProgressIndicator),
        ),
        findsNothing,
      );
      final label = find.byKey(const ValueKey('思考中…'));
      final bounds = tester.getRect(label);
      final first = find.descendant(of: label, matching: find.text('思'));
      final last = find.descendant(of: label, matching: find.text('中'));
      final baseline = tester.getTopLeft(first);
      final style = tester.widget<Text>(first).style;
      await tester.pump(const Duration(milliseconds: 860));
      expect(tester.getTopLeft(last).dy, lessThan(baseline.dy - 1));
      await tester.pump(const Duration(milliseconds: 520));
      expect(tester.getTopLeft(first).dy, lessThan(baseline.dy - 1));
      expect(tester.getRect(label), bounds);
      expect(tester.widget<Text>(first).style, style);
      await tester.pump(const Duration(milliseconds: 2700));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('推敲中…')), findsOneWidget);
      expect(tester.getTopLeft(working).dx, 16);
      expect(label, findsNothing);
      expect(find.bySemanticsLabel('思考中…'), findsOneWidget);

      streamController.add('答案');
      await tester.pump(const Duration(milliseconds: 50));
      expect(working, findsNothing);
      expect(find.textContaining('答案'), findsOneWidget);
      expect(tester.getTopLeft(find.textContaining('答案')).dx, 16);
      await streamController.close();
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'shows tool calls without reasoning and keeps them beside the final answer',
    (tester) async {
      final releaseTool = Completer<void>();
      final conversation = RagConversationService(
        retrieve: (query, articles) async => const RetrievalResult(
          articles: [],
          method: RetrievalMethod.none,
          duration: Duration.zero,
        ),
        complete:
            ({
              required String systemPrompt,
              required String userMessage,
              List<Map<String, String>> history = const [],
              double temperature = 0.3,
              int maxTokens = 800,
            }) async => fail('Agent stream should be used'),
        agentCompleteStream:
            ({
              required String systemPrompt,
              required String userMessage,
              List<Map<String, String>> history = const [],
              double temperature = 0.3,
              int maxTokens = 800,
              required bool webSearch,
              void Function(HostedAgentEvent event)? onEvent,
            }) async* {
              onEvent?.call(
                const HostedAgentEvent(
                  type: 'tool.call.started',
                  data: {
                    'callId': 'search-1',
                    'tool': 'web_search',
                    'query': '中国人口 最新数据',
                  },
                ),
              );
              await releaseTool.future;
              onEvent?.call(
                const HostedAgentEvent(
                  type: 'tool.call.completed',
                  data: {
                    'callId': 'search-1',
                    'tool': 'web_search',
                    'sourceCount': 3,
                  },
                ),
              );
              yield 'Final sourced answer [w1].';
            },
        saveLog: (_) async {},
        promptService: _TestChatPromptService(),
      );
      await pumpChat(
        tester,
        articles: [],
        settings: AppSettings(chatKnowledgeSourceIndex: 1),
        conversation: conversation,
      );

      await tester.enterText(find.byType(TextField), 'Search population');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.bySemanticsLabel('Searching the web…'), findsOneWidget);
      expect(find.textContaining('Searching the web'), findsOneWidget);
      expect(find.textContaining('中国人口 最新数据'), findsNothing);
      expect(find.textContaining('thinking'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('chat-tool-activity')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.textContaining('中国人口 最新数据'), findsOneWidget);
      expect(find.text('Running'), findsOneWidget);

      releaseTool.complete();
      await tester.pumpAndSettle();

      expect(find.textContaining('Final sourced answer'), findsOneWidget);
      expect(find.textContaining('Searching the web'), findsNothing);
      expect(find.text('3 sources'), findsOneWidget);
      expect(find.text('Running'), findsNothing);
      expect(find.textContaining('中国人口 最新数据'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.close_rounded).last);
      await tester.pumpAndSettle();
      expect(find.textContaining('中国人口 最新数据'), findsNothing);
      expect(find.text('1 call'), findsOneWidget);
    },
  );

  testWidgets(
    'empty local knowledge completes the placeholder instead of leaving dots',
    (tester) async {
      final conversation = RagConversationService(
        retrieve: (query, articles) async => const RetrievalResult(
          articles: [],
          method: RetrievalMethod.none,
          duration: Duration.zero,
        ),
        complete:
            ({
              required String systemPrompt,
              required String userMessage,
              List<Map<String, String>> history = const [],
              double temperature = 0.3,
              int maxTokens = 800,
            }) async => 'unused',
        saveLog: (_) async {},
        promptService: _TestChatPromptService(),
      );
      await pumpChat(
        tester,
        articles: [],
        settings: AppSettings(chatKnowledgeSourceIndex: 0),
        conversation: conversation,
      );

      await tester.enterText(find.byType(TextField), 'What did I save?');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();

      expect(
        find.text(
          'Your Memora is empty. Process some memories first, then come back to ask questions.',
        ),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.send_rounded), findsOneWidget);
    },
  );

  testWidgets(
    'empty local result persists sticky private provenance on both messages',
    (tester) async {
      final createdAt = DateTime.utc(2026, 8, 23);
      final thread = ChatThread(
        id: 'private-thread',
        title: 'Private history',
        createdAt: createdAt,
        updatedAt: createdAt.add(const Duration(seconds: 1)),
      );
      final conversation = RagConversationService(
        retrieve: (query, articles) async => const RetrievalResult(
          articles: [],
          method: RetrievalMethod.none,
          duration: Duration.zero,
        ),
        complete:
            ({
              required String systemPrompt,
              required String userMessage,
              List<Map<String, String>> history = const [],
              double temperature = 0.3,
              int maxTokens = 800,
            }) async => 'unused',
        saveLog: (_) async {},
        promptService: _TestChatPromptService(),
      );
      final repository = await pumpChat(
        tester,
        articles: [],
        threads: [thread],
        messages: [
          ChatMessageRecord(
            id: 'private-user',
            threadId: thread.id,
            role: ChatMessageRole.user,
            content: 'Private question',
            createdAt: createdAt,
            privateEvidenceUsed: true,
          ),
          ChatMessageRecord(
            id: 'private-assistant',
            threadId: thread.id,
            role: ChatMessageRole.assistant,
            content: 'Private answer',
            createdAt: createdAt.add(const Duration(seconds: 1)),
            privateEvidenceUsed: true,
          ),
        ],
        settings: AppSettings(chatKnowledgeSourceIndex: 0),
        conversation: conversation,
      );

      await tester.enterText(find.byType(TextField), 'What did I save next?');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();

      final records = repository.getMessages(thread.id);
      final user = records.singleWhere(
        (message) => message.content == 'What did I save next?',
      );
      final assistant = records.singleWhere((message) => message.isNoResult);
      expect(user.privateEvidenceUsed, isTrue);
      expect(assistant.privateEvidenceUsed, isTrue);
    },
  );

  testWidgets(
    'an unpaired private crash anchor keeps Web off for the next message',
    (tester) async {
      final createdAt = DateTime.utc(2026, 8, 23);
      final thread = ChatThread(
        id: 'crash-anchor-thread',
        title: 'Crash anchor',
        createdAt: createdAt,
        updatedAt: createdAt.add(const Duration(seconds: 1)),
      );
      var webSearches = 0;
      final conversation = RagConversationService(
        retrieve: (query, articles) async => const RetrievalResult(
          articles: [],
          method: RetrievalMethod.none,
          duration: Duration.zero,
        ),
        webSearch: (query, {topK = 5}) async {
          webSearches++;
          return const [];
        },
        complete:
            ({
              required String systemPrompt,
              required String userMessage,
              List<Map<String, String>> history = const [],
              double temperature = 0.3,
              int maxTokens = 800,
            }) async => 'Safe answer.',
        saveLog: (_) async {},
        promptService: _TestChatPromptService(),
      );
      final repository = await pumpChat(
        tester,
        articles: [],
        threads: [thread],
        messages: [
          ChatMessageRecord(
            id: 'crashed-private-user',
            threadId: thread.id,
            role: ChatMessageRole.user,
            content: 'Private source question',
            createdAt: createdAt,
            privateEvidenceUsed: true,
          ),
          ChatMessageRecord(
            id: 'crashed-assistant',
            threadId: thread.id,
            role: ChatMessageRole.assistant,
            content: '',
            createdAt: createdAt.add(const Duration(seconds: 1)),
            status: ChatMessageStatus.interrupted,
          ),
        ],
        settings: AppSettings(chatKnowledgeSourceIndex: 1),
        conversation: conversation,
        webSearchEnabled: true,
      );

      await tester.enterText(find.byType(TextField), 'Continue safely');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();

      expect(webSearches, 0);
      expect(find.text('Safe answer.'), findsOneWidget);
      final records = repository.getMessages(thread.id);
      final nextUser = records.singleWhere(
        (message) => message.content == 'Continue safely',
      );
      final nextAssistant = records.singleWhere(
        (message) => message.content == 'Safe answer.',
      );
      expect(nextUser.privateEvidenceUsed, isTrue);
      expect(nextAssistant.privateEvidenceUsed, isTrue);
    },
  );

  testWidgets(
    'retry regenerates the existing answer without duplicating the question',
    (tester) async {
      final article = Article(
        id: 'k1',
        url: 'https://example.com',
        title: 'AI Basics',
        source: SourcePlatform.web,
        summary: 'An intro to AI.',
        processingStatus: ProcessingStatus.completed,
      );
      var completionCalls = 0;
      final completionHistories = <List<Map<String, String>>>[];
      final conversation = RagConversationService(
        retrieve: (query, articles) async => RetrievalResult(
          articles: [article],
          method: RetrievalMethod.keyword,
          duration: Duration.zero,
        ),
        complete:
            ({
              required String systemPrompt,
              required String userMessage,
              List<Map<String, String>> history = const [],
              double temperature = 0.3,
              int maxTokens = 800,
            }) async {
              completionCalls++;
              completionHistories.add(history);
              if (completionCalls == 1) return 'First answer [1].';
              return 'Second answer [1].';
            },
        saveLog: (_) async {},
        promptService: _TestChatPromptService(),
      );

      await pumpChat(
        tester,
        articles: [article],
        settings: AppSettings(),
        conversation: conversation,
      );

      await tester.enterText(find.byType(TextField), 'What is AI?');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();

      expect(find.text('First answer [1].'), findsOneWidget);
      expect(find.byIcon(Icons.refresh_outlined), findsOneWidget);

      await tester.tap(find.byIcon(Icons.refresh_outlined));
      await tester.pumpAndSettle();

      expect(find.text('Second answer [1].'), findsOneWidget);
      expect(find.text('First answer [1].'), findsNothing);
      expect(
        find.byWidgetPredicate(
          (widget) => widget is SelectableText && widget.data == 'What is AI?',
        ),
        findsOneWidget,
      );
      expect(completionCalls, 2);
      expect(completionHistories.last, isEmpty);
    },
  );

  testWidgets('final message persistence failure releases the input', (
    tester,
  ) async {
    final article = Article(
      id: 'k1',
      url: 'https://example.com',
      title: 'AI Basics',
      source: SourcePlatform.web,
      summary: 'An intro to AI.',
      processingStatus: ProcessingStatus.completed,
    );
    final conversation = RagConversationService(
      retrieve: (query, articles) async => RetrievalResult(
        articles: [article],
        method: RetrievalMethod.keyword,
        duration: Duration.zero,
      ),
      complete:
          ({
            required String systemPrompt,
            required String userMessage,
            List<Map<String, String>> history = const [],
            double temperature = 0.3,
            int maxTokens = 800,
          }) async => 'Answer [1].',
      saveLog: (_) async {},
      promptService: _TestChatPromptService(),
    );
    await pumpChat(
      tester,
      articles: [article],
      settings: AppSettings(),
      conversation: conversation,
      failTerminalAssistantWrites: true,
    );

    await tester.enterText(find.byType(TextField), 'What is AI?');
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('could not finish this answer'), findsWidgets);
    expect(find.byIcon(Icons.send_rounded), findsOneWidget);
  });

  testWidgets('input bar and send button render', (tester) async {
    await pumpChat(tester, articles: []);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.byIcon(Icons.send_rounded), findsOneWidget);
  });

  testWidgets('keeps input focus while tools menu opens and closes', (
    tester,
  ) async {
    await pumpChat(tester, articles: []);

    bool inputHasFocus() =>
        FocusManager.instance.primaryFocus?.debugLabel == 'chat-input';

    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(inputHasFocus(), isTrue);

    await tester.tap(find.byKey(const ValueKey('chat-tools-button')));
    await tester.pump();
    expect(find.text('Tools'), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-tools-note-button')), findsNothing);
    expect(inputHasFocus(), isTrue);
    await tester.pumpAndSettle();
    expect(inputHasFocus(), isTrue);

    await tester.tapAt(const Offset(10, 10));
    await tester.pump();
    expect(inputHasFocus(), isTrue);

    await tester.pumpAndSettle();
    expect(inputHasFocus(), isTrue);
  });

  testWidgets(
    'opening chat history after chat settings does not re-focus input',
    (tester) async {
      await pumpChat(tester, articles: []);

      bool inputHasFocus() =>
          FocusManager.instance.primaryFocus?.debugLabel == 'chat-input';

      await tester.tap(find.byType(TextField));
      await tester.pump();
      expect(inputHasFocus(), isTrue);

      await tester.tap(find.byKey(const ValueKey('chat-settings-button')));
      await tester.pump();
      await tester.pumpAndSettle();
      expect(inputHasFocus(), isFalse);

      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(inputHasFocus(), isFalse);

      await tester.tap(find.byKey(const ValueKey('chat-sidebar-button')));
      await tester.pumpAndSettle();
      expect(find.text('Chat History'), findsOneWidget);
      expect(inputHasFocus(), isFalse);

      await tester.tap(find.byKey(const ValueKey('chat-sidebar-close-button')));
      await tester.pumpAndSettle();
      expect(inputHasFocus(), isFalse);
    },
  );

  testWidgets(
    'history follows a mid-page drag and settles by distance or speed',
    (tester) async {
      await pumpChat(tester, articles: []);
      final center = tester.getCenter(find.byType(ChatScreen));
      final drawer = find.byType(Drawer);

      final gesture = await tester.startGesture(center);
      await gesture.moveBy(const Offset(60, 0));
      await tester.pump();
      final first = tester.getTopRight(drawer).dx;
      expect(first, inExclusiveRange(0, 100));
      await gesture.moveBy(const Offset(40, 0));
      await tester.pump();
      expect(tester.getTopRight(drawer).dx, closeTo(first + 40, 1));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(drawer, findsNothing);

      await tester.dragFrom(center, const Offset(10, -160));
      await tester.pumpAndSettle();
      expect(drawer, findsNothing);
      await tester.flingFrom(center, const Offset(-100, 0), 1000);
      await tester.pumpAndSettle();
      expect(drawer, findsNothing);
      await tester.flingFrom(center, const Offset(100, 0), 1000);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(drawer).dx, closeTo(0, 1));
      expect(find.text('Chat History'), findsOneWidget);
    },
  );

  testWidgets('wide code scrolls horizontally without opening history', (
    tester,
  ) async {
    final now = DateTime.utc(2026, 7, 30);
    await pumpChat(
      tester,
      articles: [],
      threads: [
        ChatThread(id: 't', title: 'Code', createdAt: now, updatedAt: now),
      ],
      messages: [
        ChatMessageRecord(
          id: 'code',
          threadId: 't',
          role: ChatMessageRole.assistant,
          content: '```dart\n${'x' * 200}\n```',
          createdAt: now,
        ),
      ],
    );
    final code = find.byWidgetPredicate(
      (w) => w is SingleChildScrollView && w.scrollDirection == Axis.horizontal,
    );
    final scroll = tester.state<ScrollableState>(
      find.descendant(of: code, matching: find.byType(Scrollable)),
    );
    await tester.drag(code, const Offset(-250, 0));
    await tester.pumpAndSettle();
    expect(scroll.position.pixels, greaterThan(0));
    await tester.fling(code, const Offset(100, 0), 1000);
    await tester.pumpAndSettle();
    expect(find.byType(Drawer), findsNothing);
  });

  testWidgets('restores the most recent local chat after rebuilding', (
    tester,
  ) async {
    final now = DateTime.utc(2026, 7, 30);
    final thread = ChatThread(
      id: 'thread-1',
      title: 'Saved chat',
      createdAt: now,
      updatedAt: now,
      lastMessagePreview: 'Saved answer',
    );
    await pumpChat(
      tester,
      articles: [],
      threads: [thread],
      messages: [
        ChatMessageRecord(
          id: 'message-1',
          threadId: thread.id,
          role: ChatMessageRole.user,
          content: 'Saved question',
          createdAt: now,
        ),
        ChatMessageRecord(
          id: 'message-2',
          threadId: thread.id,
          role: ChatMessageRole.assistant,
          content: 'Saved answer',
          createdAt: now.add(const Duration(seconds: 1)),
        ),
      ],
    );

    expect(find.text('Saved question'), findsOneWidget);
    expect(find.text('Saved answer'), findsOneWidget);
    expect(find.byIcon(Icons.menu_rounded), findsOneWidget);
    expect(find.byIcon(Icons.history_rounded), findsNothing);
    expect(find.byIcon(Icons.add_comment_outlined), findsNothing);
  });

  testWidgets('top controls float without a session-title app bar', (
    tester,
  ) async {
    final now = DateTime.utc(2026, 8, 9);
    final thread = ChatThread(
      id: 'thread-top-chrome',
      title: 'Hidden session title',
      createdAt: now,
      updatedAt: now,
    );
    await pumpChat(
      tester,
      articles: [],
      threads: [thread],
      messages: [
        ChatMessageRecord(
          id: 'top-message',
          threadId: thread.id,
          role: ChatMessageRole.user,
          content: 'Message behind the top fade',
          createdAt: now,
        ),
      ],
    );

    expect(find.byType(AppBar), findsNothing);
    expect(find.text('Hidden session title'), findsNothing);
    expect(find.byKey(const ValueKey('chat-sidebar-button')), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-settings-button')), findsOneWidget);
    expect(
      tester.getCenter(find.byKey(const ValueKey('chat-sidebar-surface'))).dx,
      tester.getCenter(find.byKey(const ValueKey('chat-tools-button'))).dx,
    );
    expect(
      tester.getCenter(find.byKey(const ValueKey('chat-settings-surface'))).dx,
      tester.getCenter(find.byKey(const ValueKey('chat-send-button'))).dx,
    );
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('chat-message-list'))).dy,
      0,
    );
    expect(
      tester
          .getTopLeft(
            find.byKey(const ValueKey('chat-message-reveal-top-message')),
          )
          .dy,
      tester
              .getBottomLeft(find.byKey(const ValueKey('chat-sidebar-surface')))
              .dy +
          12,
    );

    for (final key in const [
      ValueKey('chat-sidebar-button'),
      ValueKey('chat-settings-button'),
    ]) {
      final button = tester.widget<GlassButton>(find.byKey(key));
      expect(button.material, GlassMaterial.clear);
      expect(button.iconOnly, isTrue);
      expect(button.dimension, 44);
      expect(button.foregroundColor, const Color(0xFF10273F));
    }

    final fade = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('chat-top-fade')),
    );
    final gradient = (fade.decoration as BoxDecoration).gradient!;
    expect(gradient.colors.first, Colors.white);
    expect(gradient.colors.last.a, 0);
  });

  testWidgets('top fade switches to dark in dark mode', (tester) async {
    await pumpChat(tester, articles: [], brightness: Brightness.dark);

    final fade = tester.widget<DecoratedBox>(
      find.byKey(const ValueKey('chat-top-fade')),
    );
    final gradient = (fade.decoration as BoxDecoration).gradient!;
    expect(gradient.colors.first, Colors.black);
    expect(gradient.colors.last.a, 0);

    for (final key in const [
      ValueKey('chat-sidebar-button'),
      ValueKey('chat-settings-button'),
    ]) {
      final button = tester.widget<GlassButton>(find.byKey(key));
      expect(button.material, GlassMaterial.clear);
      expect(button.iconOnly, isTrue);
      expect(button.dimension, 44);
      expect(button.foregroundColor, const Color(0xFFF5F5F7));
    }
  });

  testWidgets(
    'restores a partial killed answer and animates the loaded message',
    (tester) async {
      final now = DateTime.utc(2026, 7, 30);
      final thread = ChatThread(
        id: 'thread-interrupted',
        title: 'Interrupted chat',
        createdAt: now,
        updatedAt: now,
      );
      await pumpChat(
        tester,
        articles: [],
        threads: [thread],
        messages: [
          ChatMessageRecord(
            id: 'interrupted-question',
            threadId: thread.id,
            role: ChatMessageRole.user,
            content: 'Continue this answer',
            createdAt: now,
          ),
          ChatMessageRecord(
            id: 'interrupted-answer',
            threadId: thread.id,
            role: ChatMessageRole.assistant,
            content: 'This part was saved before the app was killed.',
            createdAt: now.add(const Duration(seconds: 1)),
            query: 'Continue this answer',
            status: ChatMessageStatus.interrupted,
          ),
        ],
      );

      expect(
        find.text('This part was saved before the app was killed.'),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.refresh_rounded), findsOneWidget);
      expect(
        find.byKey(const ValueKey('chat-message-reveal-interrupted-answer')),
        findsOneWidget,
      );
      expect(find.byType(AnimatedSize), findsOneWidget);
    },
  );

  testWidgets('jump button tracks overflow even without scrolling', (
    tester,
  ) async {
    final now = DateTime.utc(2026, 8, 1);
    final thread = ChatThread(
      id: 'resize',
      title: 'Resize',
      createdAt: now,
      updatedAt: now,
    );
    await pumpChat(
      tester,
      articles: [],
      threads: [thread],
      messages: [
        ChatMessageRecord(
          id: 'question',
          threadId: thread.id,
          role: ChatMessageRole.user,
          content: List.filled(16, 'Question').join('\n'),
          createdAt: now,
        ),
      ],
    );
    await tester.pumpAndSettle();
    final button = find.byKey(const ValueKey('chat-jump-button'));
    final list = find.byKey(const ValueKey('chat-message-list'));
    final position = tester.widget<ListView>(list).controller!.position;
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(400, 360));
    await tester.pumpAndSettle();
    expect(position.extentAfter, greaterThan(1));
    expect(button, findsOneWidget);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(position.extentAfter, lessThanOrEqualTo(1));
    expect(button, findsNothing);
    position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(button, findsOneWidget);
    await tester.binding.setSurfaceSize(const Size(400, 1000));
    await tester.pumpAndSettle();
    expect(position.maxScrollExtent, 0);
    expect(button, findsNothing);
  });

  testWidgets('left sidebar creates a new chat and lists saved chats', (
    tester,
  ) async {
    final now = DateTime.utc(2026, 8, 1);
    final thread = ChatThread(
      id: 'thread-1',
      title: 'Saved chat',
      createdAt: now,
      updatedAt: now,
      lastMessagePreview: 'Saved answer',
    );
    await pumpChat(
      tester,
      articles: [],
      threads: [thread],
      messages: [
        ChatMessageRecord(
          id: 'message-1',
          threadId: thread.id,
          role: ChatMessageRole.user,
          content: 'Saved question',
          createdAt: now,
        ),
      ],
    );

    await tester.tap(find.byKey(const ValueKey('chat-sidebar-button')));
    await tester.pumpAndSettle();

    expect(find.text('Chat History'), findsOneWidget);
    expect(find.text('New Chat'), findsOneWidget);
    expect(find.text('Saved chat'), findsWidgets);
    expect(
      find.descendant(of: find.byType(Drawer), matching: find.byType(Divider)),
      findsNothing,
    );
    final savedTile = tester.widget<ListTile>(
      find.byKey(const ValueKey('chat-thread-thread-1')),
    );
    expect(savedTile.dense, isTrue);
    expect(savedTile.visualDensity, const VisualDensity(vertical: -1));

    await tester.tap(find.byKey(const ValueKey('chat-new-thread-button')));
    await tester.pumpAndSettle();

    expect(find.text('Saved question'), findsNothing);
    expect(find.text('Explore your Memora'), findsOneWidget);
  });

  testWidgets('left sidebar switches and deletes saved chats', (tester) async {
    final now = DateTime.utc(2026, 8, 1);
    final recent = ChatThread(
      id: 'recent',
      title: 'Recent chat',
      createdAt: now,
      updatedAt: now,
      lastMessagePreview: 'Recent answer',
    );
    final older = ChatThread(
      id: 'older',
      title: 'Older chat',
      createdAt: now.subtract(const Duration(days: 1)),
      updatedAt: now.subtract(const Duration(days: 1)),
      lastMessagePreview: 'Older answer',
    );
    await pumpChat(
      tester,
      articles: [],
      threads: [recent, older],
      messages: [
        ChatMessageRecord(
          id: 'recent-message',
          threadId: recent.id,
          role: ChatMessageRole.user,
          content: 'Recent question',
          createdAt: now,
        ),
        ChatMessageRecord(
          id: 'older-message',
          threadId: older.id,
          role: ChatMessageRole.user,
          content: 'Older question',
          createdAt: now.subtract(const Duration(days: 1)),
        ),
      ],
    );

    await tester.tap(find.byKey(const ValueKey('chat-sidebar-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-thread-older')));
    await tester.pumpAndSettle();

    expect(find.text('Older question'), findsOneWidget);
    expect(find.text('Recent question'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('chat-sidebar-button')));
    await tester.pumpAndSettle();
    final olderTile = find.byKey(const ValueKey('chat-thread-older'));
    await tester.longPress(olderTile);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-thread-delete-action')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('chat-thread-older')), findsNothing);
    expect(find.byKey(const ValueKey('chat-thread-recent')), findsOneWidget);
  });

  testWidgets('history selection animates after the drawer has closed', (
    tester,
  ) async {
    final now = DateTime.utc(2026, 8, 30);
    final recent = ChatThread(
      id: 'animated-recent',
      title: 'Animated recent',
      createdAt: now,
      updatedAt: now,
    );
    final older = ChatThread(
      id: 'animated-older',
      title: 'Animated older',
      createdAt: now.subtract(const Duration(days: 1)),
      updatedAt: now.subtract(const Duration(days: 1)),
    );
    await pumpChat(
      tester,
      articles: [],
      threads: [recent, older],
      messages: [
        ChatMessageRecord(
          id: 'animated-recent-message',
          threadId: recent.id,
          role: ChatMessageRole.user,
          content: 'Current conversation',
          createdAt: now,
        ),
        ChatMessageRecord(
          id: 'animated-older-message',
          threadId: older.id,
          role: ChatMessageRole.assistant,
          content: 'Selected conversation',
          createdAt: now.subtract(const Duration(days: 1)),
        ),
      ],
    );

    await tester.tap(find.byKey(const ValueKey('chat-sidebar-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-thread-animated-older')));
    await tester.pump();

    // The conversation does not change underneath the closing drawer.
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Current conversation'), findsOneWidget);
    expect(find.text('Selected conversation'), findsNothing);

    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('Selected conversation'), findsOneWidget);
    final opacityFinder = find.byKey(
      const ValueKey('chat-conversation-opacity-animated-older'),
    );
    expect(tester.widget<Opacity>(opacityFinder).opacity, 0);

    await tester.pump(const Duration(milliseconds: 160));
    final midOpacity = tester.widget<Opacity>(opacityFinder).opacity;
    expect(midOpacity, greaterThan(0));
    expect(midOpacity, lessThan(1));

    await tester.pumpAndSettle();
    expect(tester.widget<Opacity>(opacityFinder).opacity, 1);
  });

  testWidgets('long press renames and pins a saved chat', (tester) async {
    final now = DateTime.utc(2026, 8, 9);
    final recent = ChatThread(
      id: 'recent-actions',
      title: 'Recent chat',
      createdAt: now,
      updatedAt: now,
    );
    final older = ChatThread(
      id: 'older-actions',
      title: 'Older chat',
      createdAt: now.subtract(const Duration(days: 1)),
      updatedAt: now.subtract(const Duration(days: 1)),
    );
    await pumpChat(tester, articles: [], threads: [recent, older]);
    await tester.tap(find.byKey(const ValueKey('chat-sidebar-button')));
    await tester.pumpAndSettle();

    final olderTile = find.byKey(const ValueKey('chat-thread-older-actions'));
    await tester.longPress(olderTile);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-thread-rename-action')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('chat-thread-rename-field')),
      'Renamed chat',
    );
    await tester.tap(find.byKey(const ValueKey('chat-thread-rename-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('Renamed chat'), findsOneWidget);

    await tester.longPress(olderTile);
    await tester.pumpAndSettle();
    expect(find.text('Pin'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('chat-thread-pin-action')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('chat-thread-pin-older-actions')),
      findsOneWidget,
    );
    expect(
      tester.getTopLeft(olderTile).dy,
      lessThan(
        tester
            .getTopLeft(
              find.byKey(const ValueKey('chat-thread-recent-actions')),
            )
            .dy,
      ),
    );
  });

  testWidgets(
    'new chat floats at bottom left while history bounces at both edges',
    (tester) async {
      final now = DateTime.utc(2026, 8, 9);
      final threads = List.generate(
        16,
        (index) => ChatThread(
          id: 'overflow-$index',
          title: 'Chat $index',
          createdAt: now.subtract(Duration(minutes: index)),
          updatedAt: now.subtract(Duration(minutes: index)),
        ),
      );
      await pumpChat(tester, articles: [], threads: threads);
      await tester.tap(find.byKey(const ValueKey('chat-sidebar-button')));
      await tester.pumpAndSettle();

      final list = find.byKey(const ValueKey('chat-thread-list'));
      final first = find.byKey(const ValueKey('chat-thread-overflow-0'));
      final button = find.byKey(const ValueKey('chat-new-thread-button'));
      final newChat = tester.widget<GlassButton>(button);
      final send = tester.widget<GlassButton>(
        find.byKey(const ValueKey('chat-send-button')),
      );
      expect(newChat.material, send.material);
      expect(newChat.tintColor, send.tintColor);
      expect(newChat.foregroundColor, Colors.white);
      expect(newChat.dimension, send.dimension);
      final bounds = tester.getRect(button);
      final drawer = tester.getRect(find.byType(Drawer));
      expect(bounds.left, drawer.left + 16);
      expect(bounds.bottom, drawer.bottom - 16);
      expect(bounds.width, lessThan(drawer.width * 0.6));
      final scrollable = find.descendant(
        of: list,
        matching: find.byType(Scrollable),
      );
      final position = tester.state<ScrollableState>(scrollable).position;
      expect(position.maxScrollExtent, greaterThan(0));
      final title = find.descendant(of: first, matching: find.text('Chat 0'));
      expect(tester.widget<Text>(title).style?.fontSize, 16);

      for (final atTop in [true, false]) {
        if (!atTop) {
          position.jumpTo(position.maxScrollExtent);
          await tester.pumpAndSettle();
        }
        final gesture = await tester.startGesture(tester.getCenter(list));
        final step = Offset(0, atTop ? 60 : -60);
        await gesture.moveBy(step);
        await tester.pump();
        await gesture.moveBy(step);
        await tester.pump();
        expect(position.outOfRange, isTrue);
        expect(
          tester.getRect(button),
          rectMoreOrLessEquals(bounds, epsilon: 0.01),
        );
        await gesture.up();
        await tester.pumpAndSettle();
        expect(
          position.pixels,
          atTop ? position.minScrollExtent : position.maxScrollExtent,
        );
        if (atTop) {
          expect(
            tester.getTopLeft(first).dy,
            greaterThanOrEqualTo(tester.getTopLeft(list).dy),
          );
        } else {
          final last = find.byKey(const ValueKey('chat-thread-overflow-15'));
          expect(tester.getBottomLeft(last).dy, lessThan(bounds.top));
        }
      }
    },
  );

  testWidgets('assistant answer shows a save button and saving adds a memory', (
    tester,
  ) async {
    final articles = <Article>[];
    final repository = _InMemoryArticleRepository(articles);
    final thread = ChatThread(
      id: 't1',
      title: 'Chat',
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    final messages = [
      ChatMessageRecord(
        id: 'a1',
        threadId: thread.id,
        role: ChatMessageRole.assistant,
        content: 'Here is a useful answer.',
        createdAt: DateTime.now(),
      ),
    ];

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hiveInitProvider.overrideWith((ref) => Completer<void>().future),
          languageIndexProvider.overrideWith((ref) => 2),
          settingsProvider.overrideWith(
            (ref) => _TestSettingsNotifier(ref, AppSettings()),
          ),
          articleRepositoryProvider.overrideWith((ref) async => repository),
          chatRepositoryProvider.overrideWith(
            (ref) async => _InMemoryChatRepository([thread], messages),
          ),
          // No-op sync layer: article.add() enqueues a cloud mutation.
          syncMutationProvider.overrideWith((ref) => _NoopSyncMutation()),
          processingPipelineProvider.overrideWith(
            (_) => throw StateError(
              'A saved chat answer must not start AI processing',
            ),
          ),
        ],
        child: const MaterialApp(home: ChatScreen()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();

    final saveButton = find.byKey(const ValueKey('chat-save-button-a1'));
    expect(saveButton, findsOneWidget);
    expect(
      saveButton.hitTestable(),
      findsOneWidget,
      reason: 'save button must be tappable',
    );
    expect(find.byIcon(Icons.bookmark_add_outlined), findsOneWidget);

    await tester.tap(saveButton);
    await tester.pumpAndSettle();

    final exception = tester.takeException();
    expect(exception, isNull, reason: 'save flow must not throw');
    // Any toast (success or failure) proves the save callback ran.
    expect(
      find.byType(GlassToastCard),
      findsWidgets,
      reason: 'save must produce a toast',
    );
    final snackBarText = tester
        .widget<Text>(
          find.descendant(
            of: find.byType(GlassToastCard),
            matching: find.byType(Text),
          ),
        )
        .data;
    expect(
      snackBarText,
      'Answer saved to Memora',
      reason: 'success snackbar should appear after saving, got: $snackBarText',
    );

    expect(
      articles.any((a) => a.url == 'memora://chat/a1'),
      isTrue,
      reason: 'saving an answer must preserve its text in a note',
    );
    final saved = articles.firstWhere((a) => a.url == 'memora://chat/a1');
    expect(saved.isFullText, isFalse);
    expect(saved.notes, isNotEmpty);
    expect(saved.memory, isNull);
    expect(saved.processingStatus, ProcessingStatus.completed);
    // No question text on this record, so the app title is the fallback.
    expect(saved.title, 'Memora');
  });

  testWidgets(
    'tapping a user bubble toggles copy/edit actions, copies text, and cancels edit restoring unsent draft',
    (tester) async {
      String? copiedText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              copiedText = (call.arguments as Map?)?['text'] as String?;
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );

      final now = DateTime.utc(2026, 9, 1);
      final thread = ChatThread(
        id: 't-actions',
        title: 'First question',
        createdAt: now,
        updatedAt: now,
      );
      await pumpChat(
        tester,
        articles: [],
        settings: AppSettings(chatKnowledgeSourceIndex: 1),
        threads: [thread],
        messages: [
          ChatMessageRecord(
            id: 'u1',
            threadId: thread.id,
            role: ChatMessageRole.user,
            content: 'First question',
            createdAt: now,
          ),
          ChatMessageRecord(
            id: 'a1',
            threadId: thread.id,
            role: ChatMessageRole.assistant,
            content: 'First answer',
            query: 'First question',
            createdAt: now.add(const Duration(seconds: 1)),
          ),
          ChatMessageRecord(
            id: 'u2',
            threadId: thread.id,
            role: ChatMessageRole.user,
            content: 'Second question',
            createdAt: now.add(const Duration(seconds: 2)),
          ),
          ChatMessageRecord(
            id: 'a2',
            threadId: thread.id,
            role: ChatMessageRole.assistant,
            content: 'Second answer',
            query: 'Second question',
            createdAt: now.add(const Duration(seconds: 3)),
          ),
        ],
      );

      // Actions are hidden initially.
      expect(find.byKey(const ValueKey('chat-user-copy-u1')), findsNothing);
      expect(find.byKey(const ValueKey('chat-user-edit-u1')), findsNothing);

      // Tap u1 -> shows u1 copy & edit, right-aligned and borderless.
      await tester.tap(find.byKey(const ValueKey('chat-user-bubble-u1')));
      await tester.pumpAndSettle();
      final copyFinder = find.byKey(const ValueKey('chat-user-copy-u1'));
      final editFinder = find.byKey(const ValueKey('chat-user-edit-u1'));
      final bubbleFinder = find.byKey(const ValueKey('chat-user-bubble-u1'));
      expect(copyFinder, findsOneWidget);
      expect(editFinder, findsOneWidget);
      expect(
        tester.getTopRight(editFinder).dx,
        moreOrLessEquals(tester.getTopRight(bubbleFinder).dx, epsilon: 0.1),
      );
      expect(
        tester.getTopRight(copyFinder).dx,
        lessThan(tester.getTopLeft(editFinder).dx),
      );
      final copyMaterial = tester.widget<Material>(
        find.descendant(of: copyFinder, matching: find.byType(Material)),
      );
      expect(copyMaterial.type, MaterialType.transparency);
      expect(copyMaterial.color, isNull);
      expect(
        find.descendant(of: copyFinder, matching: find.byType(InkResponse)),
        findsOneWidget,
      );

      // Tap u2 -> hides u1 actions and shows u2 actions.
      await tester.tap(find.byKey(const ValueKey('chat-user-bubble-u2')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-user-copy-u1')), findsNothing);
      expect(find.byKey(const ValueKey('chat-user-copy-u2')), findsOneWidget);

      // Long press u2 text -> hides u2 actions; long press u1 text -> shows u1 actions.
      await tester.longPress(
        find.text('Second question'),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-user-copy-u2')), findsNothing);
      await tester.longPress(
        find.text('First question'),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-user-copy-u1')), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-user-edit-u1')), findsOneWidget);

      // Long press u2 bubble -> switches to u2 actions.
      await tester.longPress(find.byKey(const ValueKey('chat-user-bubble-u2')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-user-copy-u1')), findsNothing);
      expect(find.byKey(const ValueKey('chat-user-copy-u2')), findsOneWidget);

      // Copy u2.
      await tester.tap(find.byKey(const ValueKey('chat-user-copy-u2')));
      await tester.pumpAndSettle();
      expect(copiedText, 'Second question');
      expect(find.byKey(const ValueKey('chat-user-copy-u2')), findsNothing);
      expect(find.byType(GlassToastCard), findsOneWidget);

      // Type an unsent draft, then enter edit on u1 and cancel -> draft restored.
      await tester.enterText(find.byType(TextField), 'unsent draft');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('chat-user-bubble-u1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chat-user-edit-u1')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('chat-editing-banner')), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller?.text,
        'First question',
      );

      await tester.tap(find.byKey(const ValueKey('chat-edit-cancel-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-editing-banner')), findsNothing);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller?.text,
        'unsent draft',
      );
      expect(find.text('Second answer'), findsOneWidget);
    },
  );

  testWidgets(
    'editing an earlier user message truncates later turns, preserves prior history, and regenerates',
    (tester) async {
      final recordedCalls =
          <({String userMessage, List<Map<String, String>> history})>[];
      final conversation = RagConversationService(
        retrieve: (query, articles) async => const RetrievalResult(
          articles: [],
          method: RetrievalMethod.none,
          duration: Duration.zero,
        ),
        complete:
            ({
              required String systemPrompt,
              required String userMessage,
              List<Map<String, String>> history = const [],
              double temperature = 0.3,
              int maxTokens = 800,
            }) async => 'fallback',
        completeStream:
            ({
              required String systemPrompt,
              required String userMessage,
              List<Map<String, String>> history = const [],
              double temperature = 0.3,
              int maxTokens = 800,
            }) {
              recordedCalls.add((
                userMessage: userMessage,
                history: List<Map<String, String>>.from(history),
              ));
              return Stream.value('Fresh reply #${recordedCalls.length}');
            },
        saveLog: (_) async {},
        promptService: _TestChatPromptService(),
      );

      final now = DateTime.utc(2026, 9, 2);
      final thread = ChatThread(
        id: 't-edit',
        title: 'First question',
        createdAt: now,
        updatedAt: now,
      );
      final repo = await pumpChat(
        tester,
        articles: [],
        settings: AppSettings(chatKnowledgeSourceIndex: 1),
        conversation: conversation,
        threads: [thread],
        messages: [
          ChatMessageRecord(
            id: 'u1',
            threadId: thread.id,
            role: ChatMessageRole.user,
            content: 'First question',
            createdAt: now,
          ),
          ChatMessageRecord(
            id: 'a1',
            threadId: thread.id,
            role: ChatMessageRole.assistant,
            content: 'First answer',
            query: 'First question',
            createdAt: now.add(const Duration(seconds: 1)),
          ),
          ChatMessageRecord(
            id: 'u2',
            threadId: thread.id,
            role: ChatMessageRole.user,
            content: 'Second question',
            createdAt: now.add(const Duration(seconds: 2)),
          ),
          ChatMessageRecord(
            id: 'a2',
            threadId: thread.id,
            role: ChatMessageRole.assistant,
            content: 'Second answer',
            query: 'Second question',
            createdAt: now.add(const Duration(seconds: 3)),
          ),
        ],
      );

      // Submitting unchanged text does NOT truncate or call AI.
      await tester.tap(find.byKey(const ValueKey('chat-user-bubble-u1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chat-user-edit-u1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chat-send-button')));
      await tester.pumpAndSettle();
      expect(recordedCalls, isEmpty);
      expect(find.text('Second answer'), findsOneWidget);

      // Edit u2 -> keeps [u1, a1] as prior history and truncates a2.
      await tester.tap(find.byKey(const ValueKey('chat-user-bubble-u2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chat-user-edit-u2')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Revised second question');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('chat-send-button')));
      await tester.pumpAndSettle();

      expect(recordedCalls.length, 1);
      expect(
        recordedCalls.last.userMessage,
        contains('Revised second question'),
      );
      expect(recordedCalls.last.history.length, 2);
      expect(recordedCalls.last.history[0]['content'], 'First question');
      expect(recordedCalls.last.history[1]['content'], 'First answer');
      expect(find.text('First answer'), findsOneWidget);
      expect(find.text('Revised second question'), findsOneWidget);
      expect(find.text('Fresh reply #1'), findsOneWidget);
      expect(find.text('Second answer'), findsNothing);

      // Edit u1 -> truncates a1, u2, a2, sends empty history, updates title.
      await tester.tap(find.byKey(const ValueKey('chat-user-bubble-u1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chat-user-edit-u1')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Revised first question');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('chat-send-button')));
      await tester.pumpAndSettle();

      expect(recordedCalls.length, 2);
      expect(
        recordedCalls.last.userMessage,
        contains('Revised first question'),
      );
      expect(recordedCalls.last.history, isEmpty);
      expect(repo.getThread(thread.id)?.title, 'Revised first question');
      expect(find.text('Revised first question'), findsOneWidget);
      expect(find.text('Fresh reply #2'), findsOneWidget);
      expect(find.text('First answer'), findsNothing);
      expect(find.text('Revised second question'), findsNothing);
      expect(find.text('Fresh reply #1'), findsNothing);
    },
  );
}

class _TestSettingsNotifier extends SettingsNotifier {
  _TestSettingsNotifier(super.ref, [AppSettings? settings]) {
    state = AsyncValue.data(settings ?? AppSettings());
  }
}

class _TestChatPromptService extends PromptService {
  @override
  Future<String> load(String path, [Map<String, String>? vars]) async {
    if (path == 'chat/system.txt') return 'System prompt';
    if (path == 'chat/user.txt') {
      return 'Context: ${vars?['context'] ?? ''}\n'
          'Question: ${vars?['question'] ?? ''}';
    }
    return path;
  }
}

/// In-memory [ArticleRepository] for widget tests — no Hive, no file I/O.
class _InMemoryArticleRepository implements ArticleRepository {
  final List<Article> _articles;
  _InMemoryArticleRepository(this._articles);

  @override
  Future<void> init() async {}

  @override
  List<Article> getAll() =>
      List<Article>.of(_articles)
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

  @override
  Article? getById(String id) {
    for (final a in _articles) {
      if (a.id == id) return a;
    }
    return null;
  }

  @override
  Future<void> add(Article article) async => _articles.add(article);

  @override
  Future<int> importAll(Iterable<Article> articles) async {
    _articles.addAll(articles);
    return articles.length;
  }

  @override
  Future<void> update(Article article) async {}

  @override
  Future<void> delete(String id) async =>
      _articles.removeWhere((a) => a.id == id);

  @override
  List<Article> search(String query) => getAll();

  @override
  List<Article> filterBySource(String sourceName) => getAll();

  @override
  Future<void> unsetFolder(String folderId) async {}

  @override
  Future<void> unsetFolderBatch(String folderId) async {}
}

/// No-op cloud mutation sink for tests that exercise article.add().
class _NoopSyncMutation extends SyncMutationService {
  _NoopSyncMutation()
    : super(outbox: SyncOutboxService(), shadow: SyncShadowService());

  @override
  Future<void> upsert({
    String? accountId,
    required String collection,
    required String itemId,
    required Map<String, dynamic> payload,
    int? baseEntityRevision,
    Map<String, dynamic>? basePayload,
  }) async {}
}

class _InMemoryChatRepository implements ChatRepository {
  final Map<String, ChatThread> _threads;
  final Map<String, ChatMessageRecord> _messages;
  final Map<String, PendingChatThreadDeletion> _deletions = {};
  final bool failTerminalAssistantWrites;

  _InMemoryChatRepository(
    Iterable<ChatThread> threads,
    Iterable<ChatMessageRecord> messages, {
    this.failTerminalAssistantWrites = false,
  }) : _threads = {for (final thread in threads) thread.id: thread},
       _messages = {for (final message in messages) message.id: message};

  @override
  Future<void> init() async {}

  @override
  List<ChatThread> getThreads() {
    final threads = _threads.values.toList()..sort(compareChatThreads);
    return threads;
  }

  @override
  ChatThread? getThread(String id) => _threads[id];

  @override
  List<ChatMessageRecord> getMessages(String threadId) {
    final messages =
        _messages.values
            .where((message) => message.threadId == threadId)
            .toList()
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return messages;
  }

  @override
  ChatMessageRecord? getMessage(String id) => _messages[id];

  @override
  Future<void> putThread(ChatThread thread) async {
    _threads[thread.id] = thread;
  }

  @override
  Future<ChatThread?> updateThreadIfExists(
    String id, {
    String? title,
    bool? isPinned,
    DateTime? activityAt,
    String? lastMessagePreview,
  }) async {
    final current = _threads[id];
    if (current == null) return null;
    var updated = current.copyWith(title: title, isPinned: isPinned);
    if (activityAt != null && !activityAt.isBefore(current.updatedAt)) {
      updated = updated.copyWith(
        updatedAt: activityAt,
        lastMessagePreview: lastMessagePreview,
      );
    }
    _threads[id] = updated;
    return updated;
  }

  @override
  Future<void> putMessage(ChatMessageRecord message) async {
    if (failTerminalAssistantWrites &&
        message.role == ChatMessageRole.assistant &&
        message.status != ChatMessageStatus.sending) {
      throw StateError('assistant update failed');
    }
    _messages[message.id] = message;
  }

  @override
  Future<ChatMessageRecord?> markAiRunCreateStarted({
    required String messageId,
    required String expectedRequestKey,
    required String ownerUserId,
  }) async {
    final current = _messages[messageId];
    if (current == null ||
        current.status != ChatMessageStatus.sending ||
        current.aiRunId != null ||
        current.aiRunRequestKey != expectedRequestKey ||
        (current.aiRunOwnerUserId != null &&
            current.aiRunOwnerUserId != ownerUserId)) {
      return null;
    }
    final updated = current.copyWith(aiRunOwnerUserId: ownerUserId);
    await putMessage(updated);
    return updated;
  }

  @override
  Future<ChatMessageRecord?> attachAiRunToPendingMessage({
    required String messageId,
    required String? expectedRequestKey,
    required String? expectedOwnerUserId,
    required String runId,
  }) async {
    final current = _messages[messageId];
    if (current == null ||
        !_threads.containsKey(current.threadId) ||
        current.aiRunRequestKey != expectedRequestKey ||
        current.aiRunOwnerUserId != expectedOwnerUserId ||
        (current.status != ChatMessageStatus.sending &&
            current.errorCode != 'hosted_cancel_requested')) {
      return null;
    }
    final updated = current.copyWith(aiRunId: runId, aiRunEventSeq: 0);
    try {
      await putMessage(updated);
    } on StateError {
      return null;
    }
    return updated;
  }

  @override
  Future<ChatMessageRecord?> completeAiRunReconciliationNotFound({
    required String messageId,
    required String expectedRequestKey,
    required String ownerUserId,
  }) async {
    final current = _messages[messageId];
    if (current == null ||
        current.aiRunId != null ||
        current.aiRunRequestKey != expectedRequestKey ||
        current.aiRunOwnerUserId != ownerUserId) {
      return null;
    }
    final updated = current.copyWith(
      status: ChatMessageStatus.interrupted,
      errorCode: current.errorCode == 'hosted_cancel_requested'
          ? 'hosted_run_cancelled'
          : 'hosted_run_not_found',
    );
    _messages[messageId] = updated;
    return updated;
  }

  @override
  Future<ChatMessageRecord?> requestAiRunCancellation({
    required String messageId,
    required String? expectedRequestKey,
  }) async {
    final current = _messages[messageId];
    if (current == null || current.aiRunRequestKey != expectedRequestKey) {
      return null;
    }
    final updated = current.copyWith(
      status: ChatMessageStatus.interrupted,
      errorCode: 'hosted_cancel_requested',
    );
    _messages[messageId] = updated;
    return updated;
  }

  @override
  Future<ChatMessageRecord?> completeUncreatedAiRunCancellation({
    required String messageId,
    required String? expectedRequestKey,
  }) async {
    final current = _messages[messageId];
    if (current == null ||
        current.aiRunRequestKey != expectedRequestKey ||
        current.aiRunId != null) {
      return null;
    }
    final updated = current.copyWith(
      status: ChatMessageStatus.interrupted,
      errorCode: 'hosted_run_cancelled',
    );
    _messages[messageId] = updated;
    return updated;
  }

  @override
  Future<void> deleteMessage(String id) async {
    _messages.remove(id);
  }

  @override
  List<PendingChatThreadDeletion> getPendingThreadDeletions() =>
      List.unmodifiable(_deletions.values);

  @override
  Future<PendingChatThreadDeletion> queueAiRunCancellation(
    String threadId,
    String runId, {
    String? ownerUserId,
  }) async {
    final existing = _deletions[threadId];
    final runIds = {...?existing?.aiRunIdsToCancel, runId}.toList()..sort();
    final runOwners = <String, String>{
      ...?existing?.aiRunOwnerUserIds,
      runId: ?ownerUserId,
    };
    final updated = PendingChatThreadDeletion(
      threadId: threadId,
      attachmentIds: existing?.attachmentIds ?? const [],
      aiRunIdsToCancel: runIds,
      aiRunOwnerUserIds: runOwners,
      aiRunLookups: existing?.aiRunLookups ?? const [],
      dataDeleted: true,
      revision: (existing?.revision ?? 0) + 1,
      canAcknowledge: (existing?.canAcknowledge ?? true) && ownerUserId != null,
    );
    _deletions[threadId] = updated;
    return updated;
  }

  @override
  Future<PendingChatThreadDeletion?> completeAiRunCancellation(
    String threadId,
    String runId,
  ) async {
    final existing = _deletions[threadId];
    if (existing == null) return null;
    final updated = PendingChatThreadDeletion(
      threadId: threadId,
      attachmentIds: existing.attachmentIds,
      aiRunIdsToCancel: existing.aiRunIdsToCancel
          .where((id) => id != runId)
          .toList(),
      aiRunOwnerUserIds: Map<String, String>.from(existing.aiRunOwnerUserIds)
        ..remove(runId),
      aiRunLookups: existing.aiRunLookups,
      dataDeleted: existing.dataDeleted,
      revision: existing.revision + 1,
      canAcknowledge: existing.canAcknowledge,
    );
    _deletions[threadId] = updated;
    return updated;
  }

  @override
  Future<PendingChatThreadDeletion?> resolveAiRunLookup(
    String threadId, {
    required String ownerUserId,
    required String requestKey,
    String? runId,
  }) async {
    final existing = _deletions[threadId];
    if (existing == null) return null;
    final updated = PendingChatThreadDeletion(
      threadId: threadId,
      attachmentIds: existing.attachmentIds,
      aiRunIdsToCancel: {...existing.aiRunIdsToCancel, ?runId}.toList(),
      aiRunOwnerUserIds: {...existing.aiRunOwnerUserIds, ?runId: ownerUserId},
      aiRunLookups: existing.aiRunLookups
          .where(
            (item) =>
                item.ownerUserId != ownerUserId ||
                item.requestKey != requestKey,
          )
          .toList(),
      dataDeleted: existing.dataDeleted,
      revision: existing.revision + 1,
      canAcknowledge: existing.canAcknowledge,
    );
    _deletions[threadId] = updated;
    return updated;
  }

  @override
  Future<void> completeThreadDeletion(
    String id, {
    required int expectedRevision,
  }) async {
    _deletions.remove(id);
  }

  @override
  Future<PendingChatThreadDeletion> deleteThread(String id) async {
    final runIds =
        _messages.values
            .where(
              (message) =>
                  message.threadId == id &&
                  message.aiRunId != null &&
                  (message.status == ChatMessageStatus.sending ||
                      message.errorCode == 'hosted_cancel_requested'),
            )
            .map((message) => message.aiRunId!)
            .toSet()
            .toList()
          ..sort();
    final runOwners = <String, String>{};
    var canAcknowledge = true;
    for (final message in _messages.values.where(
      (message) => message.threadId == id && runIds.contains(message.aiRunId),
    )) {
      final owner = message.aiRunOwnerUserId;
      if (owner == null) {
        canAcknowledge = false;
      } else {
        runOwners[message.aiRunId!] = owner;
      }
    }
    final lookups = _messages.values
        .where(
          (message) =>
              message.threadId == id &&
              message.aiRunId == null &&
              message.aiRunOwnerUserId != null &&
              message.aiRunRequestKey != null &&
              (message.status == ChatMessageStatus.sending ||
                  message.errorCode == 'hosted_cancel_requested'),
        )
        .map(
          (message) => PendingAiRunLookup(
            ownerUserId: message.aiRunOwnerUserId!,
            requestKey: message.aiRunRequestKey!,
          ),
        )
        .toList();
    _threads.remove(id);
    _messages.removeWhere((_, message) => message.threadId == id);
    final deletion = PendingChatThreadDeletion(
      threadId: id,
      aiRunIdsToCancel: runIds,
      aiRunOwnerUserIds: runOwners,
      aiRunLookups: lookups,
      dataDeleted: true,
      revision: 1,
      canAcknowledge: canAcknowledge,
    );
    _deletions[id] = deletion;
    return deletion;
  }
}

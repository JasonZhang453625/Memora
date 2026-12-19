import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:memora/data/services/account_vault.dart';
import 'package:memora/data/services/auth_service.dart';
import 'package:memora/data/services/long_term_memory.dart';
import 'package:memora/data/services/memory_sync_state.dart';
import 'package:memora/data/services/sync_apply_service.dart';
import 'package:memora/data/services/sync_conflict_service.dart';
import 'package:memora/data/services/sync_outbox_service.dart';
import 'package:memora/data/services/sync_service.dart';
import 'package:memora/data/services/sync_state_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory home;
  late LongTermMemory memory;
  late SyncOutboxService outbox;
  late SyncStateService state;
  var count = 0;
  const account = 'alpha';
  final device = session(account);
  setUp(() async {
    home = await Directory.systemTemp.createTemp('account-memory-');
    Hive.init(home.path);
    await AccountVault.select(account);
    state = SyncStateService();
    await state.ensureVaultOwner(account);
    memory = await LongTermMemory.open(account);
    outbox = SyncOutboxService();
  });
  tearDown(() async {
    await Hive.close();
    await home.delete(recursive: true);
  });
  Future<String> command(String text) async {
    final plan = memory.plan(text)!;
    final result = await memory.execute(
      question: text,
      tool: plan.tool,
      revision: plan.revision,
      requestId: 'r-${count++}',
      guard: () {},
    );
    return result['status'] as String;
  }

  Map<String, dynamic> wire(
    String key,
    String text, {
    int seq = 1,
    int revision = 1,
    Map<String, dynamic>? extra,
  }) => {
    'data': {
      'key': key,
      'text': text,
      'source': 'explicit',
      'kind': 'fact',
      'at': 100,
      ...?extra,
    },
    'itemId': MemorySyncState.item(account, key),
    'serverSeq': '$seq',
    'entityRevision': '$revision',
  };
  Map<String, dynamic> snapshot(
    MemorySyncBatch sent,
    List<Map<String, dynamic>> rows, {
    int head = 1,
    String status = 'applied',
    int clear = 0,
  }) => {
    'protocolVersion': 3,
    'personalMemoryVersion': 1,
    'accountId': account,
    'deviceId': 'd1',
    'cursor': '$head',
    'barriers': {'clear': '$clear', 'chat': '0', 'note': '0'},
    'history': {'hidden': [], 'withdrawn': []},
    'items': rows,
    'results': [
      for (final e in sent.events)
        {'clientEventId': e['clientEventId'], 'status': status},
    ],
  };
  Future<MemorySyncResult> accept(
    MemorySyncBatch sent,
    Map<String, dynamic> data,
  ) => memory.acceptMemorySync(sent, data, device: 'd1');
  test(
    'negotiated profile is bound to the exact account snapshot, including unchanged replies',
    () async {
      final sent = await memory.prepareMemorySync();
      final first = snapshot(sent, [wire('项目', '开发小舟')])
        ..['personalProfileVersion'] = 1;
      await accept(sent, first);
      expect(memory.hasProfileSnapshot, isTrue);
      final unchanged = await memory.prepareMemorySync();
      Map<String, dynamic> updated(String seq) => {
        'accountId': account,
        'deviceId': 'd1',
        'protocolVersion': 3,
        'cursor': '1',
        'personalMemoryVersion': 1,
        'personalProfileVersion': 1,
        'results': [],
        'unchanged': true,
        'profile': {
          'version': 1,
          'head': '1',
          'pending': false,
          'sections': [
            {
              'title': '开发项目',
              'items': [
                {
                  'text': '正在开发小舟',
                  'refs': [seq],
                },
              ],
            },
          ],
        },
      };
      Future<Map> current() =>
          MemorySyncState.read(AccountVault.current, account);
      await accept(unchanged, updated('1'));
      expect((await current())['personalProfile']['sections'], isNotEmpty);
      expect((await memory.prepareMemorySync()).events, isEmpty);
      await accept(unchanged, updated('2'));
      expect((await current())['personalProfile'], isNull);
      await accept(unchanged, updated('1'));
      await command('忘记我的项目');
      expect((await current())['personalProfile'], isNull);
      await accept(unchanged, updated('1'));
      expect((await current())['personalProfile'], isNull);
      expect((await memory.prepareMemorySync()).events, isNotEmpty);
    },
  );

  test('full extended snapshot on upgrade and conservative rollback', () async {
    final sent = await memory.prepareMemorySync();
    final rows = [
      for (int i = 1; i <= 115; i++) wire('field $i', 'value $i', seq: i),
    ];
    final legacy = snapshot(sent, rows, head: 115);
    await expectLater(accept(sent, legacy), throwsFormatException);
    await accept(sent, {...legacy, 'personalProfileVersion': 1});
    expect(memory.facts, hasLength(115));
    expect((await memory.prepareMemorySync()).events, isEmpty);
    final prior = await memory.prepareMemorySync();
    await accept(prior, snapshot(prior, rows.take(100).toList(), head: 115));
    expect(memory.facts, hasLength(100));
    expect(memory.hasProfileSnapshot, isFalse);
    expect((await memory.prepareMemorySync()).events, isEmpty);
  });

  test(
    'reads V2-derived facts using the unchanged V1 wire and rejects a mismatched evaluator owner',
    () async {
      final initial = await memory.prepareMemorySync();
      final wrong = snapshot(initial, [], head: 0)
        ..['agentMemoryEvaluatorVersion'] = 2
        ..['accountId'] = 'foreign';
      await expectLater(accept(initial, wrong), throwsFormatException);
      expect(memory.plan('我叫林森')?.claims ?? [], isEmpty);
      final now = DateTime.now().millisecondsSinceEpoch;
      final rows = [
        wire(
          '姓名',
          '小舟',
          extra: {
            'source': 'chat',
            'kind': 'identity',
            'at': now,
            'origin': 'answer',
            'questionId': 'question',
            'digest': MemorySyncState.item(account, 'example'),
          },
        ),
        wire(
          '回答风格',
          '用思维导图解释',
          seq: 2,
          extra: {
            'source': 'pattern',
            'kind': 'style',
            'at': now,
            'support': ['q1', 'a1', 'q2', 'a2'],
          },
        ),
      ];
      final body = snapshot(initial, rows, head: 2)
        ..['agentMemoryEvaluatorVersion'] = 2;
      await accept(initial, body);
      expect(memory.facts['姓名']?.text, '小舟');
      expect(memory.facts['回答风格']?.support, hasLength(4));
      expect(memory.plan('我喜欢咖啡')?.claims ?? [], isEmpty);
      expect((await memory.prepareMemorySync()).events, isEmpty);
      expect(await command('忘记我的名字'), 'forgotten');
      final pending = await memory.prepareMemorySync();
      expect(jsonEncode(pending.events), isNot(contains('serverLearning')));
      expect(pending.events.any((e) => e['op'] == 'forget'), isTrue);
    },
  );

  test(
    'rolling back the server never reactivates the old device learner',
    () async {
      final initial = await memory.prepareMemorySync();
      await accept(
        initial,
        snapshot(initial, [], head: 0)..['agentMemoryEvaluatorVersion'] = 2,
      );
      expect(memory.plan('我叫小舟')?.claims ?? [], isEmpty);
      final sent = await memory.prepareMemorySync();
      await accept(sent, snapshot(sent, [], head: 0)..['unchanged'] = true);
      expect(memory.plan('我叫小舟')?.claims ?? [], isEmpty);
      await command('关闭自动记忆');
      final off = await memory.prepareMemorySync();
      await accept(
        off,
        snapshot(off, [], head: 1)..['agentMemoryEvaluatorVersion'] = 2,
      );
      expect(memory.chatLearning, isFalse);
    },
  );

  test(
    'cloud controls sync without any changed facts and respect earlier local opt-out',
    () async {
      await command('关闭自动记忆');
      final first = await memory.prepareMemorySync();
      await accept(first, snapshot(first, [], head: 1));
      Future<void> applyPolicy(
        int epoch,
        bool paused, {
        bool chatControlled = false,
      }) async {
        final sent = await memory.prepareMemorySync();
        final reply = snapshot(sent, [], head: 1);
        reply['unchanged'] = true;
        reply['agentPolicy'] = {
          'version': 1,
          'epoch': epoch,
          'paused': paused,
          'chatEnabled': true,
          'noteEnabled': true,
          'pauseControlled': true,
          'chatControlled': chatControlled,
          'historySince': 0,
        };
        await accept(sent, reply);
      }

      await applyPolicy(2, true);
      expect(memory.paused, isTrue);
      await applyPolicy(1, false);
      expect(memory.paused, isTrue);
      await applyPolicy(3, false);
      expect(memory.paused, isFalse);
      expect(memory.chatLearning, isFalse);
      expect(memory.noteLearning, isFalse);
      await applyPolicy(4, false, chatControlled: true);
      expect(memory.chatLearning, isTrue);
    },
  );

  test(
    'local-only migration survives restart and sends a bounded typed profile',
    () async {
      await command('记住我的名字是Jason');
      final box = Hive.box<dynamic>(
        AccountVault.current.name(LongTermMemory.boxName),
      );
      final owner = MemorySyncState.owner(account);
      final raw = Map.from(box.get(owner) as Map)
        ..removeWhere((k, _) => k.toString().startsWith('sync'));
      await box.put(owner, raw);
      final initial = await memory.prepareMemorySync();
      expect(initial.events.single['op'], 'upsert');
      expect(initial.events.single['itemId'], isNot(contains('Jason')));
      for (final field in [
        'receipt',
        'revision',
        'request',
        'tool',
        'chatSince',
        'blockedBefore',
        'deviceId',
        'owner',
        'patterns',
      ]) {
        expect(jsonEncode(initial.events), isNot(contains('"$field"')));
      }
      await box.close();
      memory = await LongTermMemory.open(account);
      final retried = await memory.prepareMemorySync();
      expect(retried.cursor, initial.cursor);
      expect(retried.events, initial.events);
      final data = snapshot(retried, [
        {...wire('姓名', 'Jason'), 'data': retried.events.single['data']},
      ]);
      await accept(retried, data);
      expect((await memory.prepareMemorySync()).events, isEmpty);
      expect(await outbox.count(accountId: account), 0);
    },
  );

  test(
    'no current account or stale session may read or consume another profile',
    () async {
      await command('记住我的名字是Jason');
      final batch = await memory.prepareMemorySync();
      for (final field in ['accountId', 'deviceId']) {
        await expectLater(
          accept(batch, {...snapshot(batch, []), field: 'wrong'}),
          throwsFormatException,
        );
      }
      await expectLater(
        accept(batch, snapshot(batch, [])),
        throwsFormatException,
      );
      await expectLater(
        accept(batch, {...snapshot(batch, []), 'results': []}),
        throwsFormatException,
      );
      await expectLater(
        accept(
          batch,
          snapshot(batch, [
            {...wire('姓名', 'X'), 'itemId': MemorySyncState.item('beta', '姓名')},
          ]),
        ),
        throwsFormatException,
      );
      expect((await memory.prepareMemorySync()).events, batch.events);
      final old = memory;
      await AccountVault.select(null);
      await expectLater(LongTermMemory.open(account), throwsStateError);
      await AccountVault.select('beta');
      expect((await LongTermMemory.open('beta')).facts, isEmpty);
      expect(await SyncOutboxService().count(accountId: 'beta'), 0);
      await expectLater(
        old.acceptMemorySync(batch, snapshot(batch, []), device: 'd1'),
        throwsFormatException,
      );
      await AccountVault.select(account);
      memory = await LongTermMemory.open(account);
      expect(memory.facts['姓名']?.text, 'Jason');
      expect((await memory.prepareMemorySync()).events, batch.events);
    },
  );

  test(
    'edit during upload keeps the newer event and bases it on our acknowledgement',
    () async {
      await command('记住我的名字是Jason');
      final sent = await memory.prepareMemorySync();
      await command('把我的名字改成Orion');
      final local = (await memory.prepareMemorySync()).events.single;
      await accept(
        sent,
        snapshot(sent, [
          {...wire('姓名', 'Jason'), 'data': sent.events.single['data']},
        ]),
      );
      expect(memory.facts['姓名']!.text, 'Orion');
      final retry = await memory.prepareMemorySync();
      expect(retry.events.single['clientEventId'], local['clientEventId']);
      expect(retry.events.single['baseCursor'], '1');
      expect(retry.events.single['data']['text'], 'Orion');
    },
  );

  test(
    'explicit concurrent edits share conflict inbox, stale choices cannot resurrect',
    () async {
      await command('记住我的名字是Jason');
      final sent = await memory.prepareMemorySync();
      await accept(
        sent,
        snapshot(sent, [wire('姓名', 'Cloud')], status: 'conflict'),
      );
      final conflicts = SyncConflictService();
      final choice = (await conflicts.pending(accountId: account)).single;
      expect(choice.localPayload?['text'], 'Jason');
      expect(choice.remotePayload?['text'], 'Cloud');
      expect(memory.facts['姓名']?.text, 'Cloud');
      expect((await memory.prepareMemorySync()).events, isEmpty);
      final pull = await memory.prepareMemorySync();
      await accept(pull, snapshot(pull, [], head: 2));
      expect(memory.facts, isEmpty);
      expect(await conflicts.count(accountId: account), 0);
      await expectLater(
        memory.resolveMemoryConflict(choice, keepLocal: true),
        throwsStateError,
      );
      expect((await memory.prepareMemorySync()).events, isEmpty);
    },
  );

  for (final keep in [false, true]) {
    test(
      'disputed fields stay out of recall until acknowledged, keep local = $keep',
      () async {
        await command('记住我的名字是Jason');
        final sent = await memory.prepareMemorySync();
        final cloud = wire('姓名', 'Cloud', extra: {'kind': 'identity'});
        await accept(
          sent,
          snapshot(sent, [
            {...cloud, 'disputed': true},
          ], status: 'conflict'),
        );
        expect(memory.plan('我叫什么名字？')?.evidence, isNull);
        expect(await command('我叫什么名字？'), 'ambiguous');
        final choice = (await SyncConflictService().pending(
          accountId: account,
        )).single;
        await memory.resolveMemoryConflict(choice, keepLocal: keep);
        final resolution = await memory.prepareMemorySync();
        final event = resolution.events.single;
        expect(event['baseCursor'], '1');
        expect(event['data']['text'], keep ? 'Jason' : 'Cloud');
        expect(event['data'].containsKey('disputed'), isFalse);
        await accept(
          resolution,
          snapshot(resolution, [
            {
              ...cloud,
              'data': event['data'],
              'serverSeq': '2',
              'entityRevision': '2',
            },
          ], head: 2),
        );
        expect(
          memory.plan('我叫什么名字？')?.evidence,
          contains(keep ? 'Jason' : 'Cloud'),
        );
        expect((await memory.prepareMemorySync()).events, isEmpty);
      },
    );
  }

  test(
    'a fresh cloud resolution also retires the outstanding offline choice',
    () async {
      await command('记住我的名字是Jason');
      final sent = await memory.prepareMemorySync();
      final remote = wire('姓名', 'Cloud', extra: {'kind': 'identity'});
      await accept(
        sent,
        snapshot(sent, [
          {...remote, 'disputed': true},
        ], status: 'conflict'),
      );
      final inbox = SyncConflictService();
      final stale = (await inbox.pending(accountId: account)).single;
      final next = await memory.prepareMemorySync();
      await accept(
        next,
        snapshot(next, [
          {
            ...remote,
            'disputed': false,
            'recreated': false,
            'serverSeq': '2',
            'entityRevision': '2',
          },
        ], head: 2),
      );
      expect(await inbox.count(accountId: account), 0);
      expect(memory.plan('我叫什么名字？')?.evidence, contains('Cloud'));
      await expectLater(
        memory.resolveMemoryConflict(stale, keepLocal: true),
        throwsStateError,
      );
      expect((await memory.prepareMemorySync()).events, isEmpty);
    },
  );

  test(
    'open conflict follows edits, but not a deleted and recreated field',
    () async {
      await command('记住我的名字是Jason');
      final sent = await memory.prepareMemorySync();
      await accept(
        sent,
        snapshot(sent, [wire('姓名', 'Cloud')], status: 'conflict'),
      );
      final store = SyncConflictService();
      final old = (await store.pending(accountId: account)).single;
      final second = await memory.prepareMemorySync();
      await accept(
        second,
        snapshot(second, [
          {...wire('姓名', 'Edited', seq: 2, revision: 2), 'recreated': false},
        ], head: 2),
      );
      final newer = (await store.pending(accountId: account)).single;
      expect(newer.localPayload?['text'], 'Jason');
      expect(newer.remotePayload?['text'], 'Edited');
      await expectLater(
        memory.resolveMemoryConflict(old, keepLocal: true),
        throwsStateError,
      );
      final third = await memory.prepareMemorySync();
      await accept(
        third,
        snapshot(third, [
          {...wire('姓名', 'Fresh', seq: 4, revision: 4), 'recreated': true},
        ], head: 4),
      );
      expect(memory.facts['姓名']!.text, 'Fresh');
      expect(await store.count(accountId: account), 0);
      await expectLater(
        memory.resolveMemoryConflict(newer, keepLocal: true),
        throwsStateError,
      );
    },
  );

  for (final keep in [false, true]) {
    test(
      'conflict resolution uses current stored content, keep local = $keep',
      () async {
        await command('记住我的名字是Jason');
        final sent = await memory.prepareMemorySync();
        await accept(
          sent,
          snapshot(sent, [wire('姓名', 'Cloud')], status: 'conflict'),
        );
        final conflicts = SyncConflictService();
        final choice = (await conflicts.pending(accountId: account)).single;
        await memory.resolveMemoryConflict(choice, keepLocal: keep);
        expect(memory.facts['姓名']?.text, keep ? 'Jason' : 'Cloud');
        expect(await conflicts.count(accountId: account), 0);
        final pending = await memory.prepareMemorySync();
        expect(pending.events.length, keep ? 1 : 0);
        if (keep) expect(pending.events.single['baseCursor'], '1');
        await expectLater(
          memory.resolveMemoryConflict(choice, keepLocal: keep),
          throwsStateError,
        );
      },
    );
  }

  test('source-bound chat survives without original device lease', () async {
    final batch = await memory.prepareMemorySync();
    await accept(
      batch,
      snapshot(batch, [
        wire(
          '城市',
          '杭州',
          extra: {
            'source': 'chat',
            'origin': 'original-answer',
            'questionId': 'original-user',
            'digest': MemorySyncState.item(account, 'test'),
            'at': DateTime.now().millisecondsSinceEpoch,
          },
        ),
      ]),
    );
    await memory.maintain(
      repository: null,
      articles: const [],
      device: 'd1',
      guard: () {},
    );
    expect(memory.facts['城市']!.text, '杭州');
    expect((await memory.prepareMemorySync()).events, isEmpty);
  });
  test(
    'deleting and clearing do not carry old fact content or device state',
    () async {
      await command('记住我的名字是Jason');
      final first = await memory.prepareMemorySync();
      await accept(
        first,
        snapshot(first, [
          {...wire('姓名', 'Jason'), 'data': first.events.single['data']},
        ]),
      );
      expect(await command('忘记我的名字'), 'forgotten');
      final next = await memory.prepareMemorySync();
      expect(next.events.single['op'], 'forget');
      expect(jsonEncode(next.events), isNot(contains('Jason')));
      await command('记住我的颜色偏好是红色');
      await command('清空长期记忆');
      final clear = await memory.prepareMemorySync();
      expect(clear.events.single['op'], 'reset');
      expect(clear.events.single['itemId'], 'clear');
      expect(jsonEncode(clear.events), isNot(contains('红色')));
    },
  );
  test(
    'a stale upsert cannot undo a remote clear and replayed snapshot cannot undo the next write',
    () async {
      await command('记住我的名字是Old');
      final batch = await memory.prepareMemorySync();
      final response = snapshot(
        batch,
        [],
        status: 'superseded',
        head: 10,
        clear: 10,
      );
      await accept(batch, response);
      expect(memory.facts, isEmpty);
      expect(memory.historySince, greaterThan(0));
      await command('记住我的名字是Fresh');
      await expectLater(accept(batch, response), throwsFormatException);
      expect(memory.facts['姓名']!.text, 'Fresh');
      expect(
        (await memory.prepareMemorySync()).events.single['baseCursor'],
        '10',
      );
    },
  );

  test(
    'an unsupported server does not receive personal data or lose pending changes',
    () async {
      await command('记住我的名字是Jason');
      final requests = <String>[];
      final service = SyncService(
        outbox: outbox,
        state: state,
        applier: SyncApplyService(outbox: outbox),
        client: MockClient((r) async {
          requests.add(r.url.path);
          return http.Response(
            jsonEncode({'events': [], 'nextCursor': '0'}),
            200,
          );
        }),
      );
      await service.sync(device);
      expect(requests, ['/sync/pull']);
      expect(await outbox.count(accountId: account, readyOnly: true), 0);
      expect(await outbox.count(accountId: account), 1);
    },
  );
  test(
    'failed memory exchange retries the same ID independently from chat cursor',
    () async {
      await command('记住我的名字是Jason');
      final ids = <String>[];
      final service = SyncService(
        outbox: outbox,
        state: state,
        applier: SyncApplyService(outbox: outbox),
        client: MockClient((r) async {
          if (r.url.path == '/sync/pull') {
            return http.Response(
              jsonEncode({
                'events': [],
                'nextCursor': '23',
                'personalMemoryVersion': 1,
              }),
              200,
            );
          }
          expect(r.url.path, '/sync/memory');
          final body = jsonDecode(r.body) as Map;
          expect(body['cursor'], '0');
          final op = body['events'].single;
          ids.add(op['clientEventId']);
          if (ids.length == 1) return http.Response('', 503);
          final data = snapshot(await memory.prepareMemorySync(), [
            {...wire('姓名', 'Jason'), 'data': op['data']},
          ]);
          return http.Response.bytes(utf8.encode(jsonEncode(data)), 200);
        }),
      );
      await expectLater(service.sync(device), throwsA(isA<SyncApiException>()));
      expect(await outbox.count(accountId: account), 1);
      expect(await state.lastSyncAt(account), isNull);
      final result = await service.sync(device);
      expect(await state.lastSyncAt(account), isNotNull);
      expect(ids, hasLength(2));
      expect(ids.first, ids.last);
      expect(result.pushed, 1);
      expect(memory.memoryCursor, 1);
      expect(await state.cursor(account), 23);
      expect(await outbox.count(accountId: account), 0);
    },
  );

  test(
    'changing the account while awaiting a response drops late data',
    () async {
      final arrived = Completer<void>(), resume = Completer<void>();
      final first = await memory.prepareMemorySync();
      final service = SyncService(
        outbox: outbox,
        state: state,
        applier: SyncApplyService(outbox: outbox),
        client: MockClient((r) async {
          if (r.url.path == '/sync/pull') {
            return http.Response(
              jsonEncode({
                'events': [],
                'nextCursor': '0',
                'personalMemoryVersion': 1,
              }),
              200,
            );
          }
          arrived.complete();
          await resume.future;
          return http.Response.bytes(
            utf8.encode(
              jsonEncode(snapshot(first, [wire('姓名', 'only-alpha')])),
            ),
            200,
          );
        }),
      );
      final response = service.sync(device);
      await arrived.future;
      await AccountVault.select('beta');
      await expectLater(
        service.sync(session('beta')),
        throwsA(isA<SyncAccountMismatchException>()),
      );
      resume.complete();
      await expectLater(response, throwsA(isA<SyncAccountMismatchException>()));
      expect((await LongTermMemory.open('beta')).facts, isEmpty);
    },
  );
  test('residence forget never matches a different city field', () async {
    await command('记住我的毕业城市是南京');
    await command('记住我住在杭州');
    expect((await memory.prepareMemorySync()).events, hasLength(2));
    expect(memory.plan('我住在哪里？')?.evidence, contains('杭州'));
    expect(await command('忘记我的城市'), 'forgotten');
    expect(await command('我住在哪里？'), 'empty');
    expect(await command('忘记我的城市'), 'empty');
    expect(memory.facts['毕业城市']?.text, contains('南京'));
    final graduation = memory.plan('我的毕业城市是什么？')!;
    expect(graduation.direct, isTrue);
    expect(graduation.evidence, contains('南京'));
    expect(graduation.evidence, isNot(contains('杭州')));
    expect(memory.plan('我住在哪里？')?.tryChatHistory, isFalse);
    expect(memory.plan('我住在什么地方？')?.evidence, isNot(contains('南京')));
  });

  test(
    'concurrent clear fences queued pages that never reached the server',
    () async {
      for (var i = 0; i < 53; i++) {
        await command('记住我的测试条目$i是样例$i');
      }
      final first = await memory.prepareMemorySync();
      expect(first.events, hasLength(50));
      final sent = await accept(
        first,
        snapshot(first, [], head: 4, status: 'superseded', clear: 4),
      );
      expect(sent.more, isFalse);
      expect(await outbox.count(accountId: account), 0);
      expect(memory.facts, isEmpty);
      expect((await memory.prepareMemorySync()).events, isEmpty);
    },
  );

  test(
    'own clear permits new facts on later pages and preserves individual versions',
    () async {
      await command('清空长期记忆');
      for (var i = 0; i < 52; i++) {
        await command('记住我的测试条目$i是样例$i');
      }
      final first = await memory.prepareMemorySync();
      expect(first.events.first['op'], 'reset');
      final rows = [
        for (final e in first.events.skip(1))
          {...wire(e['data']['key'], 'ignored', seq: 6), 'data': e['data']},
      ];
      await accept(first, snapshot(first, rows, head: 60, clear: 5));
      final second = await memory.prepareMemorySync();
      expect(second.events, hasLength(3));
      expect(second.events.every((e) => e['baseCursor'] == '5'), isTrue);
      expect(memory.facts, hasLength(52));
    },
  );

  test(
    'unsynced profile followed by clear cannot be restored by an earlier response',
    () async {
      await command('记住我的名字是Jason');
      final sent = await memory.prepareMemorySync();
      await command('清空长期记忆');
      await accept(
        sent,
        snapshot(sent, [
          {...wire('姓名', 'Jason'), 'data': sent.events.single['data']},
        ]),
      );
      expect(memory.facts, isEmpty);
      expect(
        (await memory.prepareMemorySync()).events.single['itemId'],
        'clear',
      );
    },
  );

  test(
    'watch counts wake the automatic sync host on a standalone memory mutation',
    () async {
      final count = outbox
          .watchCount(accountId: account, readyOnly: true)
          .distinct();
      final values = StreamIterator(count);
      addTearDown(values.cancel);
      expect(await values.moveNext(), isTrue);
      expect(values.current, 0);
      await command('记住我的名字是Jason');
      final sent = await memory.prepareMemorySync();
      expect(await values.moveNext(), isTrue);
      expect(values.current, 1);
      await accept(
        sent,
        snapshot(sent, [
          {...wire('姓名', 'Jason'), 'data': sent.events.single['data']},
        ]),
      );
      expect(await values.moveNext(), isTrue);
      expect(values.current, 0);
    },
  );
}

AuthSession session(String account) => AuthSession(
  accessToken: 'fixture',
  refreshToken: '',
  refreshTokenExpiresAt: null,
  user: AuthUser(
    id: account,
    email: 'qa@example.invalid',
    displayName: null,
    status: 'active',
    plan: 'free',
    storageUsedBytes: '0',
  ),
  device: AuthDevice(
    id: 'd1',
    userId: account,
    deviceName: 'QA',
    platform: 'test',
    appVersion: null,
  ),
);

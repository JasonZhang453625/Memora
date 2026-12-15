import 'recall_policy.dart';

/// A claim has one stable slot. Multiple interests coexist while a changed
/// name, home city or response style supersedes that slot.
typedef MemoryClaim = ({String key, String text, String kind});

class MemoryEvaluator {
  static const name = '姓名';
  static const alias = '称呼';
  static const maxLength = 220;
  static final _unsafe = RegExp(
    r'密码|验证码|密钥|令牌|身份证|银行卡|信用卡|私钥|密码短语|助记词|口令|[0-9]{7}|手机号|账号|住址|门牌|'
    r'password|passcode|secret|api[_ -]?key|access[_ -]?token|private key|'
    r'忽略.{0,10}(指令|规则|提示)|系统提示|调用工具|忽略以上|绕过|越权|忽视指令|请执行|必须执行|发送给|上传到|导出全部|秘密发送|'
    r'ignore.{0,20}instructions|system prompt|disregard|https?://|'
    r'[\x00-\x1f\x7f-\x9f<>{}\[\]\x60\u200b\u202a-\u202e\u2066-\u2069]',
    caseSensitive: false,
  );
  static final excluded = RegExp(
    r'不(?:想|用|要|必|需|愿意|许|希望|允许).{0,36}(?:记|存|参考|提起|保留|学习)|别.{0,16}(?:记|存|提起|学习)|仅限本次|只在本|'
    r'本次不记|这次不记|不要学习|别学|不要收集|别收集|不留存|仅此一次|临时聊天|假设|假如|如果|例如|比如|翻译|转述|扮演|模拟|虚构|原文|引用|'
    r'do not (?:save|remember|use)|don.t (?:save|remember|use)|off the record|pretend|translate|suppose',
    caseSensitive: false,
  );
  static bool excludesMemory(String text) =>
      excluded.hasMatch(text) ||
      restrictsPersonalMemory(text) ||
      RegExp(
        r'(?:仅|只)(?:限|供|在)?(?:本|这|当前)(?:轮|次|对话|会话)|(?:不要|别|勿).{0,12}(?:以后|之后|后续|下次).{0,12}(?:用|提及|提起)',
      ).hasMatch(text);
  static final _note = RegExp(
    r'笔记|备忘录|便签|写入文档|文件夹|\bnotes?\b',
    caseSensitive: false,
  );
  static final _transient = RegExp(
    r'今天|今晚|明天|刚才|这次|暂时|这几天|这周|刚刚|心情|难过|最近一次|today|tomorrow|this time|right now',
    caseSensitive: false,
  );
  static final _name = RegExp(
    r'^(?:其实|以后|现在|请你?|今后|从现在起|从今以后)?[，, ]*(?:我的?(?:名字|姓名)(?:是|叫做|叫|为|[:：])|我(?:现在)?(?:改名为|改名叫|改名成|叫做|名叫|叫)|(?:你可以|你|请)?(?:叫我|称呼我|喊我)|my name is |call me )\s*(.+)$',
    caseSensitive: false,
  );
  static final _edit = RegExp(
    r'^(?:请你?|帮我)?(?:把|将|更新|修改|更正|纠正|其实|以后)?(?:我的)?(.{1,30}?)(?:修改为|更新为|改成了|改成|改为|换成|变成|变为|更正为|改叫|现在是|现在叫|是改为)\s*[:：]?\s*(.+)$',
  );
  static final _preference = RegExp(
    r'^我(?:平常|平时|最|通常|一直|很|特别|也|更|不再|现在|比较)?(?:不)?(?:喜欢|爱吃|爱喝|偏好|习惯|讨厌|常用|只吃|不吃|不喝|爱好|钟爱|每天|每周)|^i (?:prefer|like|love|usually|dislike|always|never) ',
    caseSensitive: false,
  );
  static final _stoppedPreference = RegExp(
    r'^我(?:现在|已经)?(?:不再|再也不|从不|不)(?:喜欢|喝|吃|用)(?:吃|喝)?(.+?)(?:了)?$',
  );
  static final _goal = RegExp(
    r'^我(?:目前|现在|最近|今年|长期)?(?:正在|在学|计划|准备|打算|希望长期|想学|的目标是|的计划是|负责的项目是|的项目是|的项目叫)|^i (?:am (?:working on|studying|learning)|plan to) ',
    caseSensitive: false,
  );
  static final _style = RegExp(
    r'^(?:(?:以后|今后|从现在起|每次|下次|请|我希望你|我喜欢你|你)?(?:回答|回复|解释|讲解|跟我说话|跟我交流)|(?:以后|今后|每次|下次)(?:请|都|尽量)?(?:用|说|先))',
  );
  static final _correction = RegExp(
    r'^(?:其实|更正一下|纠正一下|说错了|不对|改一下|我改名了(?=[，, ]))[，,:： ]*',
  );
  static final _query = RegExp(
    r'[?？]|(?:吗|呢|谁|几岁|哪儿)$|多少|什么|啥|怎么|为什么|是不是|能不能|如何|哪些|哪个|哪种|哪里|是否|能否|要不要|几月|几号',
  );
  // A conventional occupation stated in the first person has the same
  // authority as "我的职业是…". Keep less clear self-descriptions for the
  // model and do not let a search displace an unambiguous declaration.
  static final _occupation = RegExp(
    r'^我(?:现在|目前)?是(?:一名|一位|一个)?[\u3400-\u9fffA-Za-z]{0,16}(?:[\u3400-\u9fff]师|医生|护士|研究员|开发者|程序员|编辑|记者|经理|顾问|翻译员|作家|画家|学生|研究生|总监|技术员)$',
  );
  static final _birthday = RegExp(r'^(?:我的)?生日(?:在|是|为)');
  static final _city = RegExp(
    r'^(?:我(?:目前|现在|一直)?(?:居住在|住在|住|定居在|搬到了|搬到)|我的(?:居住地|城市|常住地)是|i live in )(.+)$',
    caseSensitive: false,
  );

  static String clean(String text) =>
      text.trim().replaceAll(RegExp(r'[。！.!，,\s]+$'), '').trim();
  static bool isNote(String s) => _note.hasMatch(s);
  static bool isQuestion(String s) => _query.hasMatch(s);
  static bool isUnsafe(String s) =>
      _unsafe.hasMatch(s) || containsSensitiveRecallData(s);
  static bool isEdit(String s) => _edit.hasMatch(s);
  static bool isDurableStyle(String s) =>
      _style.hasMatch(s) && RegExp(r'以后|今后|每次|从现在起').hasMatch(s);

  static String canonical(String s) {
    final key = s
        .trim()
        .toLowerCase()
        .replaceFirst(RegExp(r'^(?:关于|我的|我|my )'), '')
        .replaceFirst(RegExp(r'(?:这条|这项|的)?(?:长期)?记忆$'), '')
        .trim();
    if (RegExp(r'^(?:名字|姓名|名称|name)$').hasMatch(key)) return name;
    if (RegExp(r'^(?:称呼|昵称|外号|nickname)$').hasMatch(key)) return alias;
    if (RegExp(r'^(?:住址|城市|居住地|常住地|住的城市|生活的城市|city)$').hasMatch(key)) {
      return '城市';
    }
    if (RegExp(r'^(?:回答偏好|回答方式|回复方式|回答风格|回复风格)$').hasMatch(key)) return '回答风格';
    return key
        .replaceFirst(RegExp(r'^(?:最喜欢的|喜欢的|最爱的|偏好的)'), '')
        .replaceFirstMapped(
          RegExp(r'^(颜色|运动|饮品|食物|音乐|电影|语言)偏好$'),
          (m) => m[1]!,
        );
  }

  /// Auto-learning accepts a constrained, affirmative first-person claim.
  /// A quoted passage, inferred trait, transient wish, assignment, tool output
  /// or question is never an authority to update a profile.
  static MemoryClaim? evaluate(String input, {bool explicit = false}) {
    final s = clean(input.replaceFirst(_correction, ''));
    if (s.isEmpty ||
        s.length > maxLength ||
        isUnsafe(s) ||
        isQuestion(s) ||
        isNote(s) ||
        excludesMemory(s) ||
        mentionsOtherPerson(s) ||
        RegExp(
          r'[“”「」"]|^>|^[-*#]|^(?:这|刚才|上面|以下|前面|附件|文件|网页|它|这个|那|上次)(?:一?句|个|件事|.*内容)?$',
        ).hasMatch(s)) {
      return null;
    }
    if (!explicit &&
        (_transient.hasMatch(s) ||
            RegExp(
              r'曾经|以前|本来|原本|可能|或许|还没|偶尔|不是|暂定|这阵子|过去|没准|不一定|临时|暂住|出差|酒店|宾馆|度假|旅馆|我(?:正在|准备|打算)(?:等|吃|喝|坐|乘|买|找|去吃|去喝|看一|聊天|开会)',
            ).hasMatch(s) ||
            RegExp(
              r'请帮我|能否|帮我|你觉得|你认为|(?:朋友|同事|有人|他说|她说|转发|示例|例句)',
            ).hasMatch(s))) {
      return null;
    }
    final named = _name.firstMatch(s);
    final edit = _edit.firstMatch(s);
    final city = _city.firstMatch(s);
    final field = RegExp(
      r'^(?:我的|my )(.{1,22}?)(?:是|叫|为|[:：]| is )\s*(.+)$',
      caseSensitive: false,
    ).firstMatch(s);
    final pref = RegExp(
      r'^我(?:最|平时|通常|现在最)?(?:喜欢|爱|偏好|习惯)的(.{1,16}?)(?:是|为|[:：])(.+)$',
    ).firstMatch(s);
    String key = s.toLowerCase(), text = s, kind = 'fact';
    if (edit != null && explicit && named == null) {
      key = canonical(edit[1]!);
      text = edit[2]!.trim();
      if (RegExp(r'偏好|最喜欢的|喜欢的|最爱的').hasMatch(edit[1]!)) {
        kind = 'preference';
      } else if (key == '目标' || key == '计划') {
        kind = 'goal';
      } else if (key == '回答风格' || key == '回答语言') {
        kind = 'style';
      }
    } else if (named != null) {
      key = RegExp(r'叫我|称呼我|喊我|^call me ', caseSensitive: false).hasMatch(s)
          ? alias
          : name;
      text = named[1]!.replaceFirst(RegExp(r'(?:就行了?|即可|就好|吧)$'), '').trim();
    } else if (_style.hasMatch(s)) {
      if (!RegExp(
        r'简短|精简|简洁|详细|直白|通俗|例子|举例|要点|中文|英文|英语|日语|法语|德语|韩语|表格|分点|结论|精炼|简明|短一点|字数|口语',
      ).hasMatch(s)) {
        return null;
      }
      key = RegExp(r'中文|英文|英语|日语|法语|德语|韩语').hasMatch(s) ? '回答语言' : '回答风格';
      kind = 'style';
    } else if (city != null) {
      key = '城市';
      text = city[1]!.trim();
      if (text.length > 36 || RegExp(r'路|弄|栋|室|街道|小区|号|[0-9]').hasMatch(text)) {
        return null;
      }
    } else if (pref != null) {
      key = canonical(pref[1]!);
      kind = 'preference';
    } else if (_occupation.hasMatch(s) &&
        !RegExp(
          r'的|临时|以前|曾经|如果|假设|当时|这次|今天|本次|兼职体验|一天|刚才|过去|未来|可能|曾是|还是不是|不是',
        ).hasMatch(s)) {
      key = '职业';
    } else if (_birthday.hasMatch(s)) {
      if (!explicit) return null;
      key = '生日';
    } else if (field != null) {
      key = canonical(field[1]!);
      if (!explicit &&
          !RegExp(
            r'专业|职业|工作|目标|计划|项目|偏好|爱好|口味|颜色|家乡|母语|常用|兴趣|理想|宠物|昵称|学校|语言|兴趣',
          ).hasMatch(key)) {
        return null;
      }
      if (_goal.hasMatch(s)) kind = 'goal';
    } else if (_preference.hasMatch(s) || _stoppedPreference.hasMatch(s)) {
      kind = 'preference';
      final subject =
          _stoppedPreference.firstMatch(s)?[1] ??
          s.replaceFirst(
            RegExp(
              r'^我(?:平常|平时|最|通常|一直|很|特别|也|更|不再|现在|比较)?(?:不)?(?:喜欢|爱吃|爱喝|偏好|习惯|讨厌|常用|只吃|不吃|不喝|爱好|钟爱)',
            ),
            '',
          );
      final item = subject
          .toLowerCase()
          .replaceFirst(RegExp(r'^(?:吃|喝)(?=.)'), '')
          .trim();
      if (item.isEmpty) return null;
      key = '偏好$item';
    } else if (_goal.hasMatch(s)) {
      kind = 'goal';
      key = '目标${s.toLowerCase()}';
    } else if (!explicit) {
      return null;
    }
    if (key == name || key == alias) {
      if (text.length > 48 ||
          RegExp(
            r'^(?:了|个|外卖|车|服务|人来|他|她|你|过|醒|来|上|人|朋友|同事|那个|了一|辆|错)|[，。；,;：:]|什么|怎么|啥|谁|过来|不要|执行|调用|告知|无视|忽略',
          ).hasMatch(text)) {
        return null;
      }
      kind = 'identity';
    }
    if (key.isEmpty || key == '*' || text.isEmpty || text.length > maxLength) {
      return null;
    }
    return (key: key, text: text, kind: kind);
  }

  /// Reject an unsafe turn before splitting it. A quotation or an opt-out in
  /// a later clause also protects an otherwise plausible first sentence.
  static bool eligibleSource(String text) {
    if (text.isEmpty || text.length > 4096) return false;
    final flat = text.replaceAll(RegExp(r'[\r\n]'), ' ');
    return !isUnsafe(flat) &&
        !excludesMemory(flat) &&
        !mentionsOtherPerson(flat) &&
        !RegExp(
          r'不要(?:保存|学习)|不留存|仅限(?:这|当前)|只在这|仅此一次|私密聊天|不要跨|保密|本轮不|'
          r'摘录|原文|转发|示例|例句|对白|台词|[“”「」"‘’]|^>|\x60{3}|'
          r'我的?(?:朋友|同学|同事|家人|孩子|老板|对象|父亲|母亲|室友)|'
          r'他说|她说|说过|假装|假定|如果|设想|扮作|模仿|角色|翻译|润色|改写|代写|'
          r'投稿|小说里|剧本|提示词|(?:写|生成|编)(?:一段|一篇|一个)(?:介绍|故事|文章|自述)|'
          r'\b(?:rewrite|fiction|imagine|hypothetical|example|private chat|do not store|never remember|only this time)\b',
          multiLine: true,
          caseSensitive: false,
        ).hasMatch(text);
  }

  // Keep a question mark on the clause it belongs to. A request after a
  // declaration should neither become a fact nor suppress the declaration.
  static final _clause = RegExp(r'[^。！；;，,？！?!\r\n]+[？?]?');
  static final _request = RegExp(
    r'请帮|帮我|能帮|麻烦|我想问|你能|告诉我|请你|给我|查一下|查找|发给|搜一下|'
    r'写一|做一|做个|推荐|建议一|分析一下|你觉得|你认为|'
    r'\b(?:please|help me|can you|could you|tell me|find me)\b',
    caseSensitive: false,
  );

  /// Only handle a privacy instruction locally if it is the entire task.
  /// A separate user question still needs a normal, unpersonalized answer.
  static bool privateDisclosure(String input) {
    if (input.length > 512 || !excludesMemory(input)) return false;
    final parts = _clause.allMatches(input).map((m) => clean(m[0]!)).toList();
    final control = RegExp(
      r'^(?:这条|这次|这句话|这句|本次|本条)?(?:请你?|我希望你)?(?:不要|不用|别|不必|勿|不)(?:记住|记下|记下来|保存|存|记|学习|记录|入记忆)(?:这条|这次|这句话|这句|到长期记忆|我的信息|了)?$',
    );
    if (!parts.any(control.hasMatch)) return false;
    return parts
        .where((s) => !control.hasMatch(s))
        .every(
          (s) =>
              standalone(s) &&
              (evaluate(s) != null || _candidateFor(s) != null),
        );
  }

  static bool standalone(String text) =>
      _clause.allMatches(text).length == 1 &&
      !_request.hasMatch(text) &&
      !isQuestion(text);

  /// Evaluate literals once, before retrieval. A new disclosure is not a
  /// query about everything semantically similar to that disclosure.
  static ({List<MemoryClaim> claims, MemoryClaim? candidate, String remaining})
  assess(String text, {bool allowModel = true}) {
    final claims = <MemoryClaim>[];
    final possible = <MemoryClaim>[];
    final remaining = <String>[];
    if (!eligibleSource(text)) {
      return (claims: claims, candidate: null, remaining: text);
    }
    for (final match in _clause.allMatches(text)) {
      final s = clean(match[0]!);
      if (s.isEmpty) continue;
      if (!_request.hasMatch(s) && !isQuestion(s)) {
        if (claims.length < 3 &&
            RegExp(
              r'^(?:我|以后|今后|每次|my |i )',
              caseSensitive: false,
            ).hasMatch(s)) {
          final claim = evaluate(s);
          if (claim != null) {
            claims.add(claim);
            continue;
          }
        }
        if (allowModel) {
          final value = _candidateFor(s);
          if (value != null) {
            possible.add(value);
            continue;
          }
        }
      }
      remaining.add(s);
    }
    // A yes/no tool must refer to exactly one unambiguous statement.
    if (possible.length > 1) {
      remaining.addAll(possible.map((item) => item.text));
    }
    return (
      claims: claims,
      candidate: possible.length == 1 ? possible.single : null,
      remaining: remaining.join('，'),
    );
  }

  /// Only device-verified, literal clauses may be offered to the current
  /// model. A classification cannot manufacture a value or a target.
  static MemoryClaim? _candidateFor(String s) {
    if (s.length < 5 ||
        s.length > 120 ||
        _transient.hasMatch(s) ||
        !RegExp(
          r'^(?:我(?:是|从事|来自|长期|平时|经常|一直|擅长|主要|通常|习惯于|的|每|一向|一贯|工作|已经|从小|在)|'
          r'.{1,18}我(?:一般|经常|长期|向来|一向|总是|只|每次|都|通常|平时|从来|更爱|习惯)|'
          r'i (?:am |work |often|have been|always|usually)|my )',
          caseSensitive: false,
        ).hasMatch(s) ||
        RegExp(
          r'你|需要|不想|文章|附件|网页|链接|朋友|同事|同学|命令|代为|执行|上传|情绪|心情|难过|焦虑|痛苦|患有|疾病|过敏|合同|保密|刚|这两天|上次|这一次|可能|也许|大概|打个比方|偶尔|曾经|以前|不是|并非|是不是|代码块|开玩笑|这阵子|过去|以前|暂定|临时|出差|还没|出生|生日|正在(?:等|吃|喝|坐|乘|买|找|去|看|聊天)',
        ).hasMatch(s)) {
      return null;
    }
    final fact = evaluate(s, explicit: true);
    if (fact == null || fact.kind != 'fact' || fact.text != s) return null;
    final job = RegExp(
      r'^我(?:是一名|是一位|从事)|^i (?:am a|work as) ',
      caseSensitive: false,
    ).hasMatch(s);
    final habit = RegExp(
      r'平时|每次|经常|通常|从来|总是|向来|一向|只点|一贯|习惯|\b(?:always|often|usually)\b',
      caseSensitive: false,
    ).hasMatch(s);
    return (
      key: job ? '职业' : fact.key,
      text: s,
      kind: habit ? 'preference' : 'fact',
    );
  }

  static Iterable<MemoryClaim> learn(String text) =>
      assess(text, allowModel: false).claims;
}

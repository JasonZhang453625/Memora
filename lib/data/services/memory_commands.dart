import 'recall_policy.dart';

/// A claim has one stable slot. Multiple interests coexist while a changed
/// name, home city or response style supersedes that slot.
typedef MemoryClaim = ({String key, String text, String kind});

/// Compatibility grammar for explicit device commands and privacy controls.
/// There is no device learner. Ordinary messages never create local claims.
class MemoryCommands {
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
  static final _name = RegExp(
    r'^(?:其实|以后|现在|请你?|今后|从现在起|从今以后)?[，, ]*(?:我的?(?:名字|姓名)(?:是|叫做|叫|为|[:：])|我(?:现在)?(?:改名为|改名叫|改名成|叫做|名叫|叫)|(?:你可以|你|请)?(?:叫我|称呼我|喊我)|my name is |call me )\s*(.+)$',
    caseSensitive: false,
  );
  static final _edit = RegExp(
    r'^(?:请你?|帮我)?(?:把|将|更新|修改|更正|纠正|其实|以后)?(?:我的)?(.{1,30}?)(?:修改为|更新为|改成了|改成|改为|换成|变成|变为|更正为|改叫|现在是|现在叫|是改为)\s*[:：]?\s*(.+)$',
  );
  static final _correction = RegExp(
    r'^(?:其实|更正一下|纠正一下|说错了|不对|改一下|我改名了(?=[，, ]))[，,:： ]*',
  );
  static final _query = RegExp(
    r'[?？]|(?:吗|呢|谁|几岁|哪儿)$|多少|什么|啥|怎么|为什么|是不是|能不能|如何|哪些|哪个|哪种|哪里|是否|能否|要不要|几月|几号',
  );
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
        .replaceFirstMapped(RegExp(r'^(.+)偏好$'), (match) => match[1]!);
  }

  /// Only parse text authorized by the user's explicit save or correction.
  static MemoryClaim? parseExplicit(String input) {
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
    final named = _name.firstMatch(s);
    final edit = _edit.firstMatch(s);
    final city = _city.firstMatch(s);
    final field = RegExp(
      r'^(?:我的|我(?:最)?(?:喜欢|偏好|爱)的|my )(.{1,22}?)(?:是|叫|为|[:：]| is )\s*(.+)$',
      caseSensitive: false,
    ).firstMatch(s);
    String key = s.toLowerCase(), text = s, kind = 'fact';
    if (edit != null && named == null) {
      key = canonical(edit[1]!);
      text = edit[2]!.trim();
    } else if (named != null) {
      key = RegExp(r'叫我|称呼我|喊我|^call me ', caseSensitive: false).hasMatch(s)
          ? alias
          : name;
      text = named[1]!.replaceFirst(RegExp(r'(?:就行了?|即可|就好|吧)$'), '').trim();
    } else if (city != null) {
      key = '城市';
      text = city[1]!.trim();
      if (text.length > 36 || RegExp(r'路|弄|栋|室|街道|小区|号|[0-9]').hasMatch(text)) {
        return null;
      }
    } else if (field != null) {
      key = canonical(field[1]!);
    } else if (RegExp(r'^(?:以后|今后|从现在起)(?:请)?(?:回答|回复)').hasMatch(s)) {
      key = '回答风格';
      kind = 'style';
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
        .where((part) => !control.hasMatch(part))
        .every(
          (part) =>
              !_request.hasMatch(part) && !isQuestion(part) && !isNote(part),
        );
  }
}

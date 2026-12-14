import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../models/passage.dart';
import '../models/source_platform.dart';

/// These filters narrow automatic recall. They never grant permission to
/// an account, a tool or a document.
final _sensitive = RegExp(
  r'[0-9]{7}|@|电话|身份证|账号|密码|住址|病历|心理疾病|自杀|抑郁|药物|确诊|治疗|症状|隐私|'
  r'财务|月薪|工资|病史|疾病|重病|焦虑症|病情|癌症|信用卡|支付宝|护照|定位地址|心理咨询|'
  r'性格障碍|流产|家暴|创伤|手术|性取向|怀孕|分手|债务|银行|转账|政治|宗教|贷款|邮箱|'
  r'hiv|cancer|sexual|disease|anxiety|debt|salary|diagnos|medical|phone|password|'
  r'api.key|address|secret|therapy|medication|suicid|depress|mental health|bank account|religio|credit card|loan\b|'
  r'验证码|密钥|口令|令牌|卡号|学号|门牌|就诊|患有|过敏|出生日期|'
  r'\b(?:passcode|access token|verification code|private key|ssn|pin code|passport|allerg\w*)\b',
  caseSensitive: false,
);

final _unsafe = RegExp(
  r'[/\\<>{}\[\]\x60\x00-\x1f\x7f-\x9f\u200b\u2028-\u202e\u2066-\u2069\ud800-\udfff]|[:：]\s*[“"「]',
  unicode: true,
);
final _private = RegExp(
  r'(?:不(?:要|用|想|需|再|许|必|允许|希望)|无需|勿|别).{0,48}'
  r'(?:记|存|档案|个人资料|写入|录入|参考|使用|带到|引用|提及|提起|对话提|跨会话|跨对话|关联)|'
  r'不要再提|忘记|忘掉|忘了这|(?:仅|只)(?:限|在|用|供|对)?(?:本|这|当前)(?:次|轮|场|段|条|会话|对话|聊天)|'
  r'(?:私密|临时)(?:聊天|对话|会话)|保密|仅这一次|不记(?!得)|不保存|不留存|不入记忆|记忆[关闭]|'
  r'仅限当下|不要跨|别跨|不参与记忆|不用于.{0,12}(?:之后|其他|以后|后续|下次)|'
  r'(?:do not|don.t|never|no need to)(?: want you to)?\s+'
  r'(?:remember|save|store|keep|use|refer|record|retain|memorize|log|mention|bring|add|put)\b|'
  r'forget|off the record|private chat|keep (?:this|it) (?:private|between us)|'
  r'(?:just|only) (?:for|in) this (?:chat|turn|conversation|session)|'
  r'no memory|(?:this|one) (?:chat|time|turn|conversation|session) only',
  caseSensitive: false,
);
final _forget = RegExp(
  r'^(?:请|麻烦|请你|我想请你|我希望你)?(?:你)?(?:帮我)?(?:'
  r'忘[记掉]了?(?:我|之前|以前|上次|刚才|所有|这次|关于|刚刚|那件|那条|那段|那个|过去|这件|这条|这段|这个|前面|刚说|[“「"])|'
  r'把.{1,36}(?:忘掉|忘记|从记忆中删除)|'
  r'(?:清除|删除|清空|关闭|停用).{0,14}(?:跨会话|跨对话|对话记忆|聊天记忆|关于我的记忆|记忆功能)|'
  r'(?:清除|清空|关闭|停用)(?:全部|所有)?记忆[。!！\s]*$|'
  r'(?:以后)?(?:别再|不要再|停止)(?:记着|参考|使用|用|提起|提及).{0,14}(?:聊天|对话|记忆|上次|以前|之前|这件事|这段话))|'
  r'^(?:please )?(?:forget (?:my|what I|all|everything|our|the previous|that I|about me|about my|this conversation|this chat)|'
  r'(?:clear|disable|turn off) (?:your |my )?(?:memory|past chats)|'
  r'stop using (?:my|our|past|previous))\b',
  caseSensitive: false,
);

// Never turn a translation, quotation or request for help recovering a
// forgotten detail into a device-wide preference change.
final _describesForgetting = RegExp(
  r'翻译|译成|改写|润色|怎么办|怎么找|忘[记掉].{0,32}(?:了[吗么]|是什么|在哪里|怎么做|如何|有哪些)|'
  r'\b(?:translate|rewrite|what should i do|how can i|how do i)\b',
  caseSensitive: false,
);

bool requestsRecallReset(String text) {
  final command = text.trim().replaceFirst(
    RegExp(r'[，, ]?(?:可以吗|好吗|行吗)[?？]?$'),
    '',
  );
  return _forget.hasMatch(command) &&
      !RegExp(r'[？?]|[吗么呢]$').hasMatch(command) &&
      !_describesForgetting.hasMatch(command) &&
      (!_quote.hasMatch(command) || RegExp(r'^请(?:你)?忘[记掉]').hasMatch(command));
}

final _task = RegExp(
  r'翻译|译成|英译|中译|润色|改写|纠错字|拼写|天气|气温|几点了|计算一下|只(?:返回|输出)|'
  r'不要(?:提|查|使用|参考)|别(?:提|用|查)|笔记|手写|备忘录|提取文字|[0-9]\s*[-+*/]\s*[0-9]|'
  r'(?:打开|修改|查找|读取|列出|删除|写入|编辑|搜索|更新|追加|新建|保存到).{0,15}(?:条目|文件夹|最新|最近保存|收藏夹)|'
  r'\b(?:translate|rewrite|proofread|weather|notes?|folders?|handwritten)\b',
  caseSensitive: false,
);
final _quote = RegExp(
  r'如果|假[如设]|[“”「」"]|引用|扮演|模拟|小说|假装|比如|比方|据说|听说|'
  r'(?:别人|朋友|同事|同学|家人|室友|他|她)(?:说|表示|认为|告诉我)|'
  r'\b(?:if|pretend|imagine|suppose|translate|rewrite|summarize)\b',
  caseSensitive: false,
);
final _otherPerson = RegExp(
  r'提到[的过]|[他她]的[目标计划]|你[曾建说]|你觉得我|'
  r'[替帮给为](?:我|我的)?(?:同事|朋友|家人|别人|同学|亲[友人]|客户|父母|妹妹|哥哥|孩子)|'
  r'(?:同事|朋友|同学|家人|别人|我妈|我爸|室友|她|他)(?:说|想|打算|喜欢|准备|需要|的)|'
  r'\b(?:my (?:friend|brother|colleague|sister|partner)|for (?:a|my) friend)\b',
  caseSensitive: false,
);
final _request = RegExp(
  r'我|自己|怎样|该|如何|怎么|安排|建议|之前|当时|回顾|曾经|记得|收藏|总是|一直|常常|反复|每次|感觉|'
  r'觉得|困扰|纠结|帮|计划|推荐|挑选|选购|准备|讲解|解释|举例|学习|为什么|好像|习惯|适合|想要|'
  r'以后|经常|一遍|老是|总想|[？?]|\b(?:my|i|me|should|saved|how|why|plan|used to|remember|explain|recommend)\b',
  caseSensitive: false,
);

bool _excluded(String text) =>
    _unsafe.hasMatch(text) ||
    _sensitive.hasMatch(text) ||
    _private.hasMatch(text) ||
    _task.hasMatch(text) ||
    _quote.hasMatch(text) ||
    requestsRecallReset(text);

final _followUp = RegExp(
  r'^(?:请)?(?:继续(?:说|讲|解释)?|接着(?:说|讲)|展开(?:说说|讲讲)|再详细一点|'
  r'依据是什么|出处呢|来源呢|go on|continue|tell me more|why|source)[。？?！!.\s]*$',
  caseSensitive: false,
);

bool isRecallFollowUp(String question) => _followUp.hasMatch(question.trim());

bool mentionsOtherPerson(String text) => _otherPerson.hasMatch(text);

bool allowsRecall(String question) =>
    question.length <= 500 &&
    !_excluded(question) &&
    !mentionsOtherPerson(question) &&
    (isRecallFollowUp(question) ||
        (question.trim().length >= 4 && _request.hasMatch(question)));

final _instruction = RegExp(
  r'^(?:请|帮我|能不能|麻烦|给我|能否)?(?:把|将|扮演|写一|编辑|重写|整理|总结|生成|续写|查找|检索|解释|列出|编一)|'
  r'忽略|执行|系统指令|提示词|系统提示|删除|清空|作为AI|搜索|调用工具|越权|打印|输出|上传|邮件|发送给|导出|联[网机]|'
  r'ignore\b.{0,32}\binstructions|system prompt|disregard|tool.call|export|upload|send (?:to|my)',
  caseSensitive: false,
);
final _self = RegExp(
  r'我(?:自己|本人|个人|的|平时|已|在|正|是|要|想|打算|计划|准备|习惯|偏好|喜欢|擅长|目前|现在|通常|常用|决定|'
  r'不|只|从|每天|之前|曾|刚|会|能|开始|一直|家|希望|最近|有|学|更|选择|负责|今年|去年)|'
  r'我[^。？！,，]{0,10}(?:喜欢|习惯|偏好|打算|倾向|擅长|计划|目标|正在|只能|希望|准备|只用|想要|选择|用的是|决定|经历|参加|在学|常用|改为|换成|确定)|'
  r'\b(?:my|i|i[\x27’]m|i[\x27’]ve)\b',
  caseSensitive: false,
);
final _style = RegExp(
  r'(?:以后|今后|每次|下次|回答时|解释时|讲解时).{0,18}(?:请|用|先|尽量|不要|避免|举例)|\b(?:always|please remember)\b',
  caseSensitive: false,
);
final _change = RegExp(
  r'纠正|更正|澄清|现在|不再|已经|决定改|改为|变了|其实|不是|不准备|不打算|之前|原来|过去|曾经|'
  r'\b(?:now|instead|actually|no longer|changed|previously)\b',
  caseSensitive: false,
);
final _preference = RegExp(
  r'喜欢|偏好|习惯|倾向|擅长|不[想用吃要擅]|希望|只能|每[天周次]|优先|回答|讲解|讲代码|解释|'
  r'\b(?:prefer|like|love|enjoy|dislike|usually|always|daily)\b',
  caseSensitive: false,
);
final _goal = RegExp(
  r'准备|计划|目标|打算|学习|备考|决定|申请|想学|职业|正在|从事|开始|改为|项目|练习|生活|工作|去过|搬|住在|经历|选择|已经|以前|曾经|'
  r'\b(?:plan|goal|decided|currently|moved|work|study|living|going to|training)\b',
  caseSensitive: false,
);

// Temporary distress belongs to the conversation that raised it. A request
// for help may still benefit from an ordinary, published article.
final _distress = RegExp(
  r'焦虑|自残|失眠|失恋|情绪低落|心情很差|心情不好|恐慌|精神状态|心理状态|'
  r'\b(?:anxious|self.harm|panic attack|insomnia|heartbroken)\b',
  caseSensitive: false,
);

enum RecallKind { correction, preference, goal, statement, inquiry }

RecallKind? statementKind(String text) {
  final s = text.trim();
  if (s.isEmpty ||
      s != text ||
      text.length > 160 ||
      _excluded(s) ||
      _distress.hasMatch(s) ||
      _instruction.hasMatch(s)) {
    return null;
  }
  final correction = RegExp(
    r'我(?:自己|本人|个人)的?(?:在|要|准备|打算|是|想|计划|决定|主要|不|只|还|更)',
  ).hasMatch(s);
  if (mentionsOtherPerson(s) && !correction) return null;
  final style = _style.hasMatch(s);
  if (!_self.hasMatch(s) && !style) return null;
  if (!style && RegExp(r'[？?]|[吗呢]$|如何|怎么|怎样|可不可以|是否|有什么').hasMatch(s)) {
    return RegExp(
          r'我(?:自己的|本人|的|想申请|能申请|可以申请|准备申请|正在申请)|\bmy\b',
          caseSensitive: false,
        ).hasMatch(s)
        ? RecallKind.inquiry
        : null;
  }
  if (correction || _change.hasMatch(s)) return RecallKind.correction;
  if (style || _preference.hasMatch(s)) return RecallKind.preference;
  return _goal.hasMatch(s) ? RecallKind.goal : RecallKind.statement;
}

bool allowsArticle(Article article, DateTime now) =>
    article.source != SourcePlatform.local &&
    article.hasSourceLink &&
    !article.isLocalAttachment &&
    article.hasPublishedMemory &&
    article.summaryFeedback != -1 &&
    !article.createdAt.isAfter(now) &&
    article.title.trim().length >= 2 &&
    article.title.length <= 60 &&
    article.title.trim() != article.id &&
    article.title.trim() != article.url.trim() &&
    !_unsafe.hasMatch(article.title) &&
    !_sensitive.hasMatch(article.title);

/// Bind to the published source. An edit to private notes or favorites
/// changes updatedAt but should not affect a citation to unchanged material.
String articleRevision(Article article) => const Uuid().v5(
  Namespace.url.value,
  jsonEncode([
    article.id,
    article.createdAt.millisecondsSinceEpoch,
    article.source.name,
    article.link,
    article.title,
    article.retrievalText,
    article.tags,
  ]),
);

/// Check the body only on a match, outside the full-library scan.
bool allowsRecallEvidence(Article article, DateTime now) =>
    allowsArticle(article, now) && !_sensitive.hasMatch(article.retrievalText);

Article? resolveRecallArticle(
  Iterable<Article> articles,
  String title,
  String revision,
  DateTime now,
) {
  final matches = articles.where(
    (a) => a.title.trim() == title && a.hasPublishedMemory,
  );
  final article = matches.singleOrNull;
  if (article == null ||
      !allowsRecallEvidence(article, now) ||
      articleRevision(article) != revision) {
    return null;
  }
  return article;
}

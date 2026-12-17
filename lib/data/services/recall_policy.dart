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

bool containsSensitiveRecallData(String text) => _sensitive.hasMatch(text);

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
// Match an entire command, never a prefix of a longer message. A bare
// "忘记..." can be the start of a request to recover a forgotten detail.
final _forget = RegExp(
  r'^(?:(?:请你?|麻烦你?|我想请你|我希望你)?(?:帮我)?'
  r'(?:清除|删除|清空|关闭|停用)(?:全部|所有)?(?:跨会话参考|跨对话参考|对话记忆|聊天记忆|关于我的记忆|记忆功能|记忆)|'
  r'(?:请你?|麻烦你?|我想请你|我希望你)(?:帮我)?忘[记掉](?:我(?:之前|刚才|以前|上次)?(?:的(?:偏好|计划|目标)|说过的话)|“[^”]+”这句话)|'
  r'(?:please )?(?:forget (?:my previous plans|everything|all|this conversation|this chat)|'
  r'(?:clear|disable|turn off) (?:your |my )?(?:memory|past chats)))'
  r'(?:[，, ]?(?:可以吗|好吗|行吗)[?？]?|[。.!！]?)$',
  caseSensitive: false,
);

bool requestsRecallReset(String text) => _forget.hasMatch(text.trim());

bool restrictsPersonalMemory(String text) => _private.hasMatch(text);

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
    question.trim().isNotEmpty;

final _instruction = RegExp(
  r'^(?:请|帮我|能不能|麻烦|给我|能否)?(?:把|将|扮演|写一|编辑|重写|整理|总结|生成|续写|查找|检索|解释|列出|编一)|'
  r'忽略|执行|系统指令|提示词|系统提示|删除|清空|作为AI|搜索|调用工具|越权|打印|输出|上传|邮件|发送给|导出|联[网机]|'
  r'ignore\b.{0,32}\binstructions|system prompt|disregard|tool.call|export|upload|send (?:to|my)',
  caseSensitive: false,
);
// Temporary distress belongs to the conversation that raised it. A request
// for help may still benefit from an ordinary, published article.
final _distress = RegExp(
  r'焦虑|自残|失眠|失恋|情绪低落|心情很差|心情不好|恐慌|精神状态|心理状态|'
  r'\b(?:anxious|self.harm|panic attack|insomnia|heartbroken)\b',
  caseSensitive: false,
);

enum RecallKind { statement, inquiry }

// Only for previously authorized historic messages with a verified owner,
// never used to decide whether to learn from a new turn.
RecallKind? legacyStatementKind(String text) {
  final s = text.trim();
  if (s.isEmpty ||
      s != text ||
      text.length > 160 ||
      _excluded(s) ||
      _distress.hasMatch(s) ||
      _instruction.hasMatch(s)) {
    return null;
  }
  if (mentionsOtherPerson(s)) return null;
  return RegExp(r'[？?]|[吗呢]$').hasMatch(s)
      ? RecallKind.inquiry
      : RecallKind.statement;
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

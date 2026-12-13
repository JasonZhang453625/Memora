import 'locale_strings.dart';

/// Backend skill names hidden from the client skill picker and mention menu.
const Set<String> kHiddenSkillNames = {
  'source-compare',
  'memory-timeline',
  'evidence-check',
};

/// Whether a server-advertised skill should be displayed in client UI.
bool isVisibleSkill(String name) =>
    !kHiddenSkillNames.contains(name.trim().toLowerCase());

/// Returns the user-facing display name for a skill.
String localizedSkillTitle(LocaleStrings s, {required String name}) {
  switch (name.trim().toLowerCase()) {
    case 'active-recall':
      return s.isChinese ? '复习出题' : 'review-quiz';
    default:
      return name;
  }
}

/// Returns a user-facing description for a server-owned Pi Skill.
///
/// The catalog remains authoritative for names and the original English
/// description. Chinese builds translate the small, controlled set of Skills
/// currently exposed by the Memora Agent. Unknown future Skills get a safe
/// Chinese explanation instead of leaking an untranslated backend string.
String localizedSkillDescription(
  LocaleStrings s, {
  required String name,
  required String description,
}) {
  final normalizedDescription = description.trim();
  if (!s.isChinese || _containsChinese(normalizedDescription)) {
    return normalizedDescription;
  }

  switch (name.trim().toLowerCase()) {
    case 'office':
      return '使用专用工具读取和搜索本轮上传的 PDF、Word 与 Excel 文件。按问题定位页码或工作表，再选择性读取。此技能提供工作步骤，不控制工具权限；不包含文档编辑、生成或 OCR，托管模式需要联网。';
    case 'memora-assistant':
      return '结合可用的个人记忆上下文和工具回答记忆海问题，不虚构来源。';
    case 'web-research':
      return '在最新信息或外部证据有助于回答，或用户明确要求搜索时指导网页搜索。是否允许联网由联网开关控制。';
    case 'memory-brief':
      return '记忆简报。从相关收藏和笔记提炼要点，附来源和待确认的问题。';
    case 'active-recall':
      return '复习出题。用收藏内容出复习题，附答案、易错点和出处。';
    case 'related-memories':
      return '关联记忆。从资料库中找出能互相印证、补充或反驳的内容，建议交叉引用。';
    default:
      return '由当前记忆海智能体提供的“$name”技能，具体能力以服务端配置为准。';
  }
}

bool _containsChinese(String value) =>
    RegExp(r'[\u3400-\u9fff]').hasMatch(value);

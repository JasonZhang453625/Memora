/// Built-in account avatar presets rendered from bundled SVG assets.
class AvatarPreset {
  /// Stable identifier persisted in settings. Never rename or reuse an id.
  final String id;
  final String asset;
  final String zhName;
  final String enName;

  const AvatarPreset({
    required this.id,
    required this.asset,
    required this.zhName,
    required this.enName,
  });

  String name({required bool zh}) => zh ? zhName : enName;
}

/// Persisted value meaning "no preset selected" (default Memora logo avatar).
const String kDefaultAvatarId = '';

const List<AvatarPreset> kAvatarPresets = [
  AvatarPreset(
    id: 'cat',
    asset: 'assets/avatars/cat.svg',
    zhName: '橘猫',
    enName: 'Tabby',
  ),
  AvatarPreset(
    id: 'fox',
    asset: 'assets/avatars/fox.svg',
    zhName: '狐狸',
    enName: 'Fox',
  ),
  AvatarPreset(
    id: 'panda',
    asset: 'assets/avatars/panda.svg',
    zhName: '熊猫',
    enName: 'Panda',
  ),
  AvatarPreset(
    id: 'bunny',
    asset: 'assets/avatars/bunny.svg',
    zhName: '兔子',
    enName: 'Bunny',
  ),
  AvatarPreset(
    id: 'owl',
    asset: 'assets/avatars/owl.svg',
    zhName: '猫头鹰',
    enName: 'Owl',
  ),
  AvatarPreset(
    id: 'penguin',
    asset: 'assets/avatars/penguin.svg',
    zhName: '企鹅',
    enName: 'Penguin',
  ),
  AvatarPreset(
    id: 'shiba',
    asset: 'assets/avatars/shiba.svg',
    zhName: '柴犬',
    enName: 'Shiba',
  ),
  AvatarPreset(
    id: 'whale',
    asset: 'assets/avatars/whale.svg',
    zhName: '小鲸鱼',
    enName: 'Whale',
  ),
];

/// Returns the preset for [id], or null for the default/unknown avatar.
AvatarPreset? avatarPresetById(String? id) {
  if (id == null || id.isEmpty) return null;
  for (final preset in kAvatarPresets) {
    if (preset.id == id) return preset;
  }
  return null;
}

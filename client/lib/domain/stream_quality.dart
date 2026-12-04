/// Remote playback only. Downloads and existing local files remain original.
enum StreamQuality {
  original('original', '原音质', '直接播放原文件，不转码'),
  aac256('aac256', '标准 · AAC 256 kbps', '减少流量，适合日常在线播放'),
  aac128('aac128', '省流 · AAC 128 kbps', '优先节省流量');

  const StreamQuality(this.wireValue, this.label, this.description);

  final String wireValue;
  final String label;
  final String description;

  static StreamQuality parse(String? value) => values.firstWhere(
    (quality) => quality.wireValue == value,
    orElse: () => aac256,
  );
}

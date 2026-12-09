import 'dart:convert';

enum AnimeJaNaiBackend {
  auto('自动'),
  tensorRT('TensorRT'),
  directML('DirectML');

  const AnimeJaNaiBackend(this.label);
  final String label;

  AnimeJaNaiBackend resolve(int? sm) {
    if (this != auto) return this;
    return sm != null && sm >= 75 ? tensorRT : directML;
  }
}

enum AnimeJaNaiProfile {
  quality(1001, '质量'),
  balanced(1002, '均衡'),
  performance(1003, '性能');

  const AnimeJaNaiProfile(this.slot, this.label);
  final int slot;
  final String label;
}

enum AnimeJaNaiPhase { off, preparing, waiting, building, active, failed }

enum AnimeJaNaiFrameMultiplier {
  x2(2),
  x3(3),
  x4(4);

  const AnimeJaNaiFrameMultiplier(this.factor);
  final int factor;
  String get label => '$factor×';
  int slot(AnimeJaNaiProfile profile, AnimeJaNaiInterpolationMode mode) =>
      profile.slot +
      (factor - 1) * 1000 +
      (mode == AnimeJaNaiInterpolationMode.fast ? 3000 : 0);
}

enum AnimeJaNaiInterpolationMode {
  full('完整（原分辨率处理）', 414),
  fast('快速（最高 540p 处理）', 4141);

  const AnimeJaNaiInterpolationMode(this.label, this.rifeModelId);
  final String label;
  final int rifeModelId;
}

enum AnimeJaNaiLook {
  original('原版（自然）'),
  sharp('Sharp1（清晰线条）');

  const AnimeJaNaiLook(this.label);
  final String label;
}

enum AnimeJaNaiAdjustment {
  sharpen('细节锐化', 0, 1),
  brightness('亮度', -30, 30),
  contrast('对比度', -50, 50),
  saturation('饱和度', -50, 50),
  gamma('伽马', -30, 30);

  const AnimeJaNaiAdjustment(this.label, this.min, this.max);
  final String label;
  final double min, max;
}

class AnimeJaNaiPicture {
  AnimeJaNaiPicture()
    : _values = List<double>.filled(AnimeJaNaiAdjustment.values.length, 0);
  final List<double> _values;
  double operator [](AnimeJaNaiAdjustment key) => _values[key.index];
  void operator []=(AnimeJaNaiAdjustment key, double value) =>
      _values[key.index] = value;
  String toStorage() => jsonEncode({
    for (final key in AnimeJaNaiAdjustment.values) key.name: this[key],
  });
  static AnimeJaNaiPicture fromStorage(String? value) {
    final result = AnimeJaNaiPicture();
    if (value == null) return result;
    final map = jsonDecode(value) as Map<String, dynamic>;
    for (final key in AnimeJaNaiAdjustment.values) {
      result[key] = (map[key.name] as num?)?.toDouble() ?? 0;
    }
    return result;
  }
}

typedef AnimeJaNaiStatus = ({
  AnimeJaNaiPhase phase,
  String message,
  String details,
});

extension AnimeJaNaiStatusFlags on AnimeJaNaiStatus {
  bool get active => phase == AnimeJaNaiPhase.active;
  bool get failed => phase == AnimeJaNaiPhase.failed;
}

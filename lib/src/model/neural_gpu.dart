/// One Vulkan device exposed by the ncnn binary.
class NeuralGpu {
  final int index;
  final String name;

  const NeuralGpu(this.index, this.name);

  /// Whether this device is probably an integrated GPU or a software
  /// rasterizer.
  ///
  /// ncnn only prints the device name, so this is a heuristic over the names
  /// Vulkan reports. It is used to pick a sane default; the user can always
  /// choose another device in the upscale settings.
  bool get isLikelyIntegrated => _looksIntegrated(name);
}

const List<String> _integratedHints = <String>[
  'llvmpipe',
  'swiftshader',
  'software',
  'intel hd',
  'intel iris',
  'iris xe',
  'uhd graphics',
  'hd graphics',
  'radeon graphics',
  'radeon(tm) graphics',
  'vega',
  'renoir',
  'cezanne',
  'picasso',
  'apu',
  'integrated',
];

bool _looksIntegrated(String name) {
  final String lower = name.toLowerCase();
  return _integratedHints.any(lower.contains);
}

/// Index of the device to use when the saved one is not available.
///
/// Prefers the first device that does not look integrated, because on Linux
/// Vulkan often enumerates the iGPU first while on Windows the discrete card
/// usually comes first — the plain `-g 0` default would silently run the
/// upscaler on the weak device.
int preferredNeuralGpuIndex(List<NeuralGpu> gpus) {
  if (gpus.isEmpty) {
    return 0;
  }
  for (final NeuralGpu gpu in gpus) {
    if (!gpu.isLikelyIntegrated) {
      return gpu.index;
    }
  }
  return gpus.first.index;
}

final RegExp _gpuLine = RegExp(r'^\s*\[(\d+)\s+([^\]]+?)\]', multiLine: true);

/// Parses the device list printed by `realcugan-ncnn-vulkan -v`:
///
/// ```
/// [0 NVIDIA GeForce GTX 1650]  queueC=2[8] ...
/// [1 AMD Radeon(TM) Graphics]  queueC=1[2] ...
/// ```
///
/// Each device is printed several times (queue, fp16, subgroup lines); the
/// index is used to keep only the first name per device.
List<NeuralGpu> parseNeuralGpus(String stderr) {
  final Map<int, String> found = <int, String>{};
  for (final RegExpMatch match in _gpuLine.allMatches(stderr)) {
    final int? index = int.tryParse(match.group(1) ?? '');
    final String name = (match.group(2) ?? '').trim();
    if (index != null && name.isNotEmpty) {
      found[index] = name;
    }
  }
  final List<NeuralGpu> result = found.entries
      .map((MapEntry<int, String> entry) => NeuralGpu(entry.key, entry.value))
      .toList()
    ..sort((NeuralGpu a, NeuralGpu b) => a.index.compareTo(b.index));
  return result;
}

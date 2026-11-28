String memberDisplayName(String? name, {String fallback = 'Family Member'}) {
  final trimmed = name?.trim();
  return trimmed == null || trimmed.isEmpty ? fallback : trimmed;
}

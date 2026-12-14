import 'transaction.dart';

/// What the Spending heatmap shades its days by: one spending category or
/// one tag. No filter is All spending. Stored ([stored], [parse]) as
/// `cat:<category id>` or `tag:<tagKey>`; the prefix keeps a category id
/// apart from a tag of the same name.
class HeatmapFilter {
  /// The category a row must carry; null for a tag filter.
  final String? categoryId;

  /// The tag a row must carry, as [tagKey] spells it; null for a category
  /// filter.
  final String? tag;

  const HeatmapFilter.category(String id) : categoryId = id, tag = null;

  HeatmapFilter.tag(String name) : categoryId = null, tag = tagKey(name);

  /// The setting's value.
  String get stored => categoryId != null ? 'cat:$categoryId' : 'tag:$tag';

  /// [stored]'s filter; null for anything else (All spending).
  static HeatmapFilter? parse(String? stored) {
    if (stored == null) return null;
    if (stored.startsWith('cat:') && stored.length > 4) {
      return HeatmapFilter.category(stored.substring(4));
    }
    if (stored.startsWith('tag:') && stored.length > 4) {
      return HeatmapFilter.tag(stored.substring(4));
    }
    return null;
  }

  /// Whether [t] counts for this filter: its own category (each part of a
  /// category split is a row of its own), or any of its tags by [tagKey].
  bool matches(Tx t) => categoryId != null
      ? t.categoryId == categoryId
      : t.tags.any((x) => tagKey(x) == tag);

  @override
  bool operator ==(Object other) =>
      other is HeatmapFilter && other.stored == stored;

  @override
  int get hashCode => stored.hashCode;
}

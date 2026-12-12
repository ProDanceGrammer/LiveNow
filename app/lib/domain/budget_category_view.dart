import 'name_sort.dart';

/// What the Categories board can be ordered by.
enum CategorySortField {
  name('Name'),
  plan('Plan'),
  fact('Fact'),
  urgency('Urgency');

  final String label;
  const CategorySortField(this.label);
}

class CategorySortKey {
  final CategorySortField field;
  final bool ascending;
  const CategorySortKey(this.field, {this.ascending = true});

  CategorySortKey toggled() => CategorySortKey(field, ascending: !ascending);

  @override
  bool operator ==(Object other) =>
      other is CategorySortKey &&
      other.field == field &&
      other.ascending == ascending;

  @override
  int get hashCode => Object.hash(field, ascending);
}

/// The default order: by name, A-Z.
const List<CategorySortKey> kDefaultCategorySort = [
  CategorySortKey(CategorySortField.name),
];

/// The least a category must tell the arranging rules.
class CategoryInfo {
  const CategoryInfo(this.id, this.name, this.parentId);

  final String id;
  final String name;
  final String? parentId;
}

/// One line of the board: which category, how deep it is indented and, for a
/// group, whether it is folded.
class CategoryRow {
  const CategoryRow(
    this.id, {
    this.depth = 0,
    this.hasChildren = false,
    this.collapsed = false,
  });

  final String id;
  final int depth;
  final bool hasChildren;
  final bool collapsed;

  @override
  bool operator ==(Object other) =>
      other is CategoryRow &&
      other.id == id &&
      other.depth == depth &&
      other.hasChildren == hasChildren &&
      other.collapsed == collapsed;

  @override
  int get hashCode => Object.hash(id, depth, hasChildren, collapsed);
}

/// The lines of the Categories board.
///
/// **Tree** (default): siblings are ordered inside each parent by [sort]; a
/// group carries its children and sorts by its own total ([plan] / [fact] are
/// the SIGNED base-currency totals, compared by size: income and expense alike).
/// A folded group ([collapsed]) hides its children. A [query] keeps the matching
/// categories, their ancestors (so the indentation still makes sense) and the
/// children of a matching group; [collapsed] still folds groups then (the
/// caller passes a separate, search-only folded set).
///
/// **Flat** ([flat]): only the categories without children (the ones that hold
/// transactions), no indentation, ordered by the same keys.
///
/// A category whose parent does not exist counts as top level; a parent loop
/// cannot hang it.
List<CategoryRow> arrangeCategoryRows({
  required List<CategoryInfo> categories,
  required Map<String, double> plan,
  required Map<String, double> fact,
  Map<String, double> urgency = const {},
  List<CategorySortKey> sort = kDefaultCategorySort,
  String query = '',
  Set<String> collapsed = const {},
  bool flat = false,
}) {
  final byId = {for (final c in categories) c.id: c};
  final kids = <String?, List<CategoryInfo>>{};
  for (final c in categories) {
    final parent = c.parentId != null && byId.containsKey(c.parentId)
        ? c.parentId
        : null;
    kids.putIfAbsent(parent, () => []).add(c);
  }
  bool hasKids(String id) => kids[id]?.isNotEmpty ?? false;

  int compare(CategoryInfo a, CategoryInfo b) {
    for (final key in sort) {
      final c = _compareOn(key, a, b, plan, fact, urgency);
      if (c != 0) return c;
    }
    return compareIgnoringEmoji(a.name, b.name);
  }

  final q = query.trim().toLowerCase();
  final matches = <String>{
    for (final c in categories)
      if (q.isEmpty || c.name.toLowerCase().contains(q)) c.id,
  };

  if (flat) {
    final leaves = [
      for (final c in categories)
        if (!hasKids(c.id) && matches.contains(c.id)) c,
    ]..sort(compare);
    return [for (final c in leaves) CategoryRow(c.id)];
  }

  // Visible set for a search: matches + their ancestors + children of matches.
  Set<String>? visible;
  if (q.isNotEmpty) {
    visible = {};
    void addAncestors(String id) {
      var current = byId[id]?.parentId;
      final guard = <String>{id};
      while (current != null && byId.containsKey(current) && guard.add(current)) {
        visible!.add(current);
        current = byId[current]!.parentId;
      }
    }

    void addDescendants(String id, Set<String> seen) {
      for (final k in kids[id] ?? const <CategoryInfo>[]) {
        if (!seen.add(k.id)) continue;
        visible!.add(k.id);
        addDescendants(k.id, seen);
      }
    }

    for (final id in matches) {
      visible.add(id);
      addAncestors(id);
      addDescendants(id, {id});
    }
  }

  final out = <CategoryRow>[];
  final seen = <String>{};
  void walk(String? parent, int depth) {
    final list = [...?kids[parent]]..sort(compare);
    for (final c in list) {
      if (!seen.add(c.id)) continue;
      if (visible != null && !visible.contains(c.id)) continue;
      final group = hasKids(c.id);
      final folded = group && collapsed.contains(c.id);
      out.add(
        CategoryRow(
          c.id,
          depth: depth,
          hasChildren: group,
          collapsed: folded,
        ),
      );
      if (!folded) walk(c.id, depth + 1);
    }
  }

  walk(null, 0);
  return out;
}

int _compareOn(
  CategorySortKey key,
  CategoryInfo a,
  CategoryInfo b,
  Map<String, double> plan,
  Map<String, double> fact,
  Map<String, double> urgency,
) {
  int dir(int c) => key.ascending ? c : -c;
  int nullsLast(double? x, double? y) {
    if (x == null && y == null) return 0;
    if (x == null) return 1;
    if (y == null) return -1;
    return dir(x.compareTo(y));
  }

  switch (key.field) {
    case CategorySortField.name:
      return dir(compareIgnoringEmoji(a.name, b.name));
    case CategorySortField.plan:
      return nullsLast(plan[a.id]?.abs(), plan[b.id]?.abs());
    case CategorySortField.fact:
      return nullsLast(fact[a.id]?.abs(), fact[b.id]?.abs());
    case CategorySortField.urgency:
      return nullsLast(urgency[a.id], urgency[b.id]);
  }
}

/// The folded set that shows exactly [level] levels of the hierarchy (1 = only
/// the top-level categories, 2 = top level and their children, ...); a null
/// [level] opens everything. Groups at depth >= level - 1 are folded (deeper
/// ones too, so opening a level keeps their folding). A parent loop cannot hang
/// it: the depth walk stops on a repeated id.
Set<String> collapsedForLevel(List<CategoryInfo> categories, int? level) {
  if (level == null) return const {};
  final byId = {for (final c in categories) c.id: c};
  final groups = <String>{
    for (final c in categories)
      if (c.parentId != null && byId.containsKey(c.parentId)) c.parentId!,
  };
  int depthOf(CategoryInfo c) {
    var depth = 0;
    final seen = <String>{c.id};
    var p = c.parentId;
    while (p != null && byId.containsKey(p) && seen.add(p)) {
      depth++;
      p = byId[p]!.parentId;
    }
    return depth;
  }

  return {
    for (final c in categories)
      if (groups.contains(c.id) && depthOf(c) >= level - 1) c.id,
  };
}

/// The Categories bar under a row: a standard progress bar with a 100 % marker.
/// Everything is a fraction of the track width.
///
/// The bar fills `fact / plan`; once the row is OVER its plan the marker shows
/// where 100 % is and the bar runs on to the right in proportion, so each row
/// scales to ITS OWN maximum (`scale = max(1, ratio)`): a row at 320 % has its
/// marker at 1/3.2 of the width, a row at 120 % at 1/1.2. Within plan the bar
/// simply fills `ratio` of the track and no marker is drawn.
///
/// [over] = spending above the plan (an expense over its plan: the part after
/// the marker is red); an income above its plan is good, never "over". Absolute
/// values are compared (a refund counts by size). No plan but a fact fills the
/// whole track; neither draws nothing.
({double fill, double marker, bool showMarker, bool over}) barGeometry({
  required double plan,
  required double fact,
  required bool isIncome,
}) {
  if (plan.abs() < 0.005) {
    final any = fact.abs() >= 0.005;
    return (
      fill: any ? 1.0 : 0.0,
      marker: 1.0,
      showMarker: false,
      over: any && !isIncome,
    );
  }
  final ratio = fact.abs() / plan.abs();
  final scale = ratio > 1 ? ratio : 1.0;
  final over = ratio > 1.0001;
  return (
    fill: ratio / scale,
    marker: 1 / scale,
    showMarker: over,
    over: over && !isIncome,
  );
}

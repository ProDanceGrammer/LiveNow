import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database.dart';
import '../../domain/ai/ai_protocol.dart';
import '../../domain/name_sort.dart';
import '../../domain/search_match.dart';
import '../dialog_stack.dart';
import '../providers.dart';
import 'app_search_field.dart';

/// The place picked for a new category and how to say it ("🛒 Продукти ›
/// Соуси (new)", or "top level").
typedef PickedCategoryPlace = ({NewCategoryPlace place, String label});

/// Asks where the NEW category [newName] goes: under a category that can hold
/// sub-categories (a group, or one without transactions of its own), at the
/// top level, or inside a NEW parent, which is then placed the same way (so a
/// chain of new parents is possible). [suggestedParentId] (the assistant's
/// group) is offered first. Null = cancelled.
Future<PickedCategoryPlace?> showCategoryPlacePicker(
  BuildContext context, {
  required String newName,
  String? suggestedParentId,
  bool forParent = false,
}) => showStackedDialog<PickedCategoryPlace>(
  context: context,
  builder: (_) => _PlacePicker(
    newName: newName,
    suggestedParentId: suggestedParentId,
    forParent: forParent,
  ),
);

class _PlacePicker extends ConsumerStatefulWidget {
  const _PlacePicker({
    required this.newName,
    required this.suggestedParentId,
    required this.forParent,
  });

  final String newName;
  final String? suggestedParentId;

  /// Placing a new PARENT (the second step): titled so.
  final bool forParent;

  @override
  ConsumerState<_PlacePicker> createState() => _PlacePickerState();
}

class _PlacePickerState extends ConsumerState<_PlacePicker> {
  final _query = TextEditingController();
  final _newParent = TextEditingController();
  bool _typingParent = false;
  bool _loaded = false;

  /// Categories that may get a sub-category, with their full path.
  List<({BudgetCategory c, String path})> _valid = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _query.dispose();
    _newParent.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final db = ref.read(databaseProvider);
    final cats = await db.select(db.budgetCategoriesTable).get();
    final rows = await db
        .customSelect(
          'SELECT category_id AS id, COUNT(*) AS n FROM budget_transactions '
          'WHERE category_id IS NOT NULL GROUP BY category_id',
        )
        .get();
    final withTx = {for (final r in rows) r.read<String>('id')};
    final byId = {for (final c in cats) c.id: c};
    String path(BudgetCategory c) {
      final names = <String>[c.name];
      var p = byId[c.parentId];
      var guard = 0;
      while (p != null && guard++ < 50) {
        names.insert(0, p.name);
        p = byId[p.parentId];
      }
      return names.join(' › ');
    }

    final valid = [
      for (final c in cats)
        if (!withTx.contains(c.id)) (c: c, path: path(c)),
    ]..sort((a, b) => compareIgnoringEmoji(a.path, b.path));
    if (!mounted) return;
    setState(() {
      _valid = valid;
      _loaded = true;
    });
  }

  void _pickParent(({BudgetCategory c, String path}) p) => Navigator.of(context).pop(
    (place: NewCategoryPlace(anchorId: p.c.id), label: p.path),
  );

  void _pickTop() => Navigator.of(context).pop(
    (place: const NewCategoryPlace(), label: 'top level'),
  );

  /// A new parent: it is placed by the same picker, then this category goes in it.
  Future<void> _pickNewParent() async {
    final name = _newParent.text.trim();
    if (name.isEmpty) return;
    final navigator = Navigator.of(context);
    final inner = await showCategoryPlacePicker(
      context,
      newName: name,
      forParent: true,
    );
    if (inner == null || !mounted) return;
    if (inner.place.newParents.length >= NewCategoryPlace.maxNewParents) return;
    final where = inner.place.isTopLevel ? name : '${inner.label} › $name';
    navigator.pop((place: inner.place.withNewParent(name), label: '$where (new)'));
  }

  @override
  Widget build(BuildContext context) {
    final q = _query.text.trim();
    final suggested = _valid.where((v) => v.c.id == widget.suggestedParentId).firstOrNull;
    final list = q.isEmpty ? _valid : rankMatches(_valid, q, (v) => [v.c.name, v.path]);
    final theme = Theme.of(context);
    return AlertDialog(
      key: const ValueKey('place-picker'),
      title: Text(
        widget.forParent
            ? 'Where does the new parent «${widget.newName}» go?'
            : 'Where does «${widget.newName}» go?',
      ),
      content: SizedBox(
        width: 400,
        height: 460,
        child: Column(
          children: [
            AppSearchField(
              key: const ValueKey('place-search'),
              controller: _query,
              decoration: const InputDecoration(
                hintText: 'Search a parent category',
                prefixIcon: Icon(Icons.search),
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: !_loaded
                  ? const Center(child: CircularProgressIndicator())
                  : ListView(
                      children: [
                        if (q.isEmpty && suggested != null)
                          ListTile(
                            key: const ValueKey('place-suggested'),
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.star_outline),
                            title: Text(suggested.path),
                            subtitle: const Text('Suggested'),
                            onTap: () => _pickParent(suggested),
                          ),
                        ListTile(
                          key: const ValueKey('place-top'),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.vertical_align_top),
                          title: const Text('No parent (top level)'),
                          onTap: _pickTop,
                        ),
                        if (!_typingParent)
                          ListTile(
                            key: const ValueKey('place-new-parent'),
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.create_new_folder_outlined),
                            title: const Text('New parent category…'),
                            onTap: () => setState(() => _typingParent = true),
                          )
                        else
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    key: const ValueKey('place-new-parent-name'),
                                    controller: _newParent,
                                    autofocus: true,
                                    decoration: const InputDecoration(
                                      labelText: 'New parent name',
                                      isDense: true,
                                    ),
                                    onChanged: (_) => setState(() {}),
                                    onSubmitted: (_) => _pickNewParent(),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                FilledButton(
                                  key: const ValueKey('place-new-parent-next'),
                                  onPressed: _newParent.text.trim().isEmpty ? null : _pickNewParent,
                                  child: const Text('Next'),
                                ),
                              ],
                            ),
                          ),
                        const Divider(),
                        if (list.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Text(
                              q.isEmpty ? 'No categories yet.' : 'No category like that.',
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                        for (final v in list)
                          ListTile(
                            key: ValueKey('place-parent-${v.c.id}'),
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text(v.path),
                            onTap: () => _pickParent(v),
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('place-cancel'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}

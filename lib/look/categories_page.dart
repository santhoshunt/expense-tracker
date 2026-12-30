part of '../screens/category_management.dart';

// The new look's Categories, Groups and Tags on one page, and what its
// editors draw in place of Classic's fields. The editors, their checks and
// what they save are Classic's own.

/// The categories that can be edited: every one but the two the app keeps
/// for itself, Spam and To sort.
List<TxCategory> editableCategories() => [
  for (final c in allCategories)
    if (!isToSortCategory(c.id) && c.id != kSpamCategoryId) c,
];

enum CategoriesPart {
  categories('Categories', 'New category'),
  groups('Groups', 'New group'),
  tags('Tags', 'New tag');

  const CategoriesPart(this.label, this.add);
  final String label;
  final String add;
}

class CategoriesPage extends StatefulWidget {
  /// The part it opens on.
  final CategoriesPart show;

  const CategoriesPage({super.key, this.show = CategoriesPart.categories});

  @override
  State<CategoriesPage> createState() => _CategoriesPageState();
}

class _CategoriesPageState extends State<CategoriesPage> {
  late CategoriesPart _part = widget.show;

  @override
  Widget build(BuildContext context) => LookPage(
    title: _part.label,
    actions: [
      LookButton(
        'Add',
        main: true,
        spoken: _part.add,
        onTap: () => switch (_part) {
          CategoriesPart.categories => showCategoryDialog(context),
          CategoriesPart.groups => showGroupDialog(context),
          CategoriesPart.tags => showNewTagDialog(context),
        },
      ),
    ],
    body: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(kLookSide, 0, kLookSide, 6),
          child: LookChoices([
            for (final p in CategoriesPart.values)
              LookChip(
                p.label,
                on: p == _part,
                onTap: () => setState(() => _part = p),
              ),
          ]),
        ),
        Expanded(
          child: switch (_part) {
            CategoriesPart.categories => const CategoriesTab(),
            CategoriesPart.groups => const GroupsTab(),
            CategoriesPart.tags => const TagsTab(),
          },
        ),
      ],
    ),
  );
}

extension on _CategoriesTabState {
  Widget _look(
    BuildContext context,
    FinanceProvider finance, {
    required CategoryOrder order,
    required List<TxCategory> custom,
    required List<TxCategory> builtIn,
    required bool searching,
  }) {
    String kind(TxCategory c) => c.isTransfer
        ? 'Only moves, ${moneyWay(c)}'
        : c.type == TxType.income
        ? 'Income'
        : 'Spending';
    String? group(TxCategory c) {
      final id = finance.groupIdOf(c.id);
      return finance.groups.where((g) => g.id == id).firstOrNull?.label;
    }

    void edit(TxCategory c) => showCategoryDialog(context, existing: c);
    Widget tiles(String title, bool Function(TxCategory c) holds) {
      final list = builtIn.where(holds).toList();
      return list.isEmpty
          ? const SizedBox.shrink()
          : LookSection(
              title: title,
              trailing: '${list.length}',
              children: [
                CategoryTiles(
                  categories: list,
                  action: 'Edit',
                  groupOf: group,
                  onPick: edit,
                ),
              ],
            );
    }

    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(kLookSide, 6, kLookSide, 0),
          child: LookSearchField(
            controller: _searchCtrl,
            hint: 'Search categories',
            onChanged: _onSearch,
          ),
        ),
        if (searching && custom.isEmpty && builtIn.isEmpty)
          const LookSection(
            children: [LookNote('Nothing matches your search.')],
          ),
        if (!searching || custom.isNotEmpty)
          LookSection(
            title: 'Yours',
            trailing: custom.isEmpty ? '' : '${custom.length}',
            children: [
              if (custom.isEmpty)
                const LookNote(
                  'None yet. Add one for spending or income, such as Pets, or '
                  'one that only moves money, such as Chit.',
                ),
              for (final c in custom)
                LookLine(
                  leading: CategoryMark(c),
                  title: c.label,
                  sub: [kind(c), ?group(c)].join(', '),
                  opens: true,
                  onTap: () => edit(c),
                ),
            ],
          ),
        tiles('Spending', (c) => !c.isTransfer && c.type == TxType.expense),
        tiles('Income', (c) => !c.isTransfer && c.type == TxType.income),
        tiles('Money that only moves', (c) => c.isTransfer),
        if (!searching)
          LookSection(
            title: 'Order when adding',
            children: [
              LookChoices([
                for (final (o, label) in const [
                  (CategoryOrder.mostUsed, 'Most used first'),
                  (CategoryOrder.alphabetical, 'A to Z'),
                ])
                  LookChip(
                    label,
                    on: o == order,
                    onTap: () =>
                        context.read<SettingsProvider>().setCategoryOrder(o),
                  ),
              ]),
              LookNote(
                order == CategoryOrder.mostUsed
                    ? 'By the amounts of the last three months.'
                    : 'By name.',
              ),
              const LookNote(
                'The categories that came with the app can be renamed, '
                'recoloured and grouped, but not deleted.',
              ),
            ],
          ),
      ],
    );
  }
}

/// Asks which group [c] goes in, and puts it there, with Undo.
Future<void> _putInGroup(BuildContext context, TxCategory c) async {
  final finance = context.read<FinanceProvider>();
  final messenger = ScaffoldMessenger.of(context);
  final picked = await showPickerSheet<String>(
    context: context,
    title: 'Put ${c.label} in',
    items: [
      for (final g in finance.groups)
        PickerItem(
          value: g.id,
          label: g.label,
          leading: Icon(Icons.workspaces_outlined, color: blockColor(g.color)),
        ),
    ],
  );
  final group = finance.groups.where((g) => g.id == picked?.value).firstOrNull;
  if (group == null) return;
  finance.assignCategoryToGroup(c.id, group.id);
  showUndoSnackBarOn(messenger, '${c.label} is in ${group.label}', () {
    // Moved on since: that choice stays.
    if (finance.groupIdOf(c.id) == group.id) {
      finance.assignCategoryToGroup(c.id, null);
    }
  }, icon: Icons.workspaces_outlined);
}

extension on GroupsTab {
  Widget _look(BuildContext context, FinanceProvider finance) {
    List<String> names(String id) => [
      for (final c in allCategories)
        if (finance.groupIdOf(c.id) == id) c.label,
    ];
    final alone = [
      for (final c in allCategories)
        if (finance.groupIdOf(c.id) == null &&
            finance.isGroupable(c) &&
            !isToSortCategory(c.id))
          c,
    ];
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        LookSection(
          children: [
            const LookNote(
              'A group adds up the spending of its categories, such as Needs '
              'or Wants, on the Month page.',
            ),
            if (finance.groups.isEmpty) const LookNote('No groups yet.'),
            for (final g in finance.groups)
              LookLine(
                leading: Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: blockColor(g.color),
                    borderRadius: BorderRadius.circular(
                      LookColors.of(context).isSpace ? 19 : kLookRadius,
                    ),
                  ),
                  child: const Icon(
                    Icons.workspaces_outlined,
                    size: 21,
                    color: kBlockInk,
                  ),
                ),
                title: g.label,
                sub: [
                  _memberCountLabel(finance, g.id),
                  if (names(g.id) case final list when list.isNotEmpty)
                    list.join(', '),
                ].join(': '),
                opens: true,
                onTap: () => showGroupDialog(context, existing: g),
              ),
            const LookFold(
              text:
                  'Money-out transfers in a group\'s categories count in it '
                  'too. Only categories for spending, and those that only '
                  'move money, can join one. Budgets do not depend on groups. '
                  'To move a category to another group, open the category.',
            ),
          ],
        ),
        if (finance.groups.isNotEmpty && alone.isNotEmpty)
          LookSection(
            title: 'In no group',
            trailing: '${alone.length}',
            children: [
              const LookNote(
                'These add up under Other. Tap one to put it in a group.',
              ),
              CategoryTiles(
                categories: alone,
                action: 'Choose a group for',
                onPick: (c) => _putInGroup(context, c),
              ),
            ],
          ),
      ],
    );
  }
}

/// New group and Edit group as a page.
Widget _lookGroup(
  BuildContext context, {
  required CategoryGroup? existing,
  required TextEditingController name,
  required Color color,
  required bool taken,
  required VoidCallback onChanged,
  required ValueChanged<Color> onColor,
  required VoidCallback onDelete,
  required VoidCallback onSave,
}) {
  final reason = name.text.trim().isEmpty
      ? 'Enter a name'
      : taken
      ? 'A group with this name already exists'
      : null;
  return EditorSheetBody(
    title: existing == null ? 'New group' : 'Edit group',
    menu: existing == null
        ? null
        : [
            PopupMenuItem(
              value: 'delete',
              child: Text(
                'Delete group',
                style: TextStyle(color: LookColors.of(context).out),
              ),
            ),
          ],
    menuTooltip: 'Group actions',
    onMenu: (_) => onDelete(),
    footerLabel: existing == null ? 'Create' : 'Save',
    footerReason: reason,
    onSave: reason == null ? onSave : null,
    dirty:
        name.text != (existing?.label ?? '') ||
        color != (existing?.color ?? kNoCategoryColor),
    children: [
      TextField(
        controller: name,
        autofocus: existing == null,
        textCapitalization: TextCapitalization.sentences,
        onChanged: (_) => onChanged(),
        decoration: const InputDecoration(
          labelText: 'Name',
          hintText: 'e.g. Leisure',
        ),
      ),
      const SizedBox(height: 18),
      HueColorPicker(
        value: color,
        customTitle: 'Group colour',
        onChanged: onColor,
      ),
      if (existing != null)
        LookNote(
          '${_memberCountLabel(context.read<FinanceProvider>(), existing.id)}. '
          'Deleting the group leaves its categories in no group.',
        ),
    ],
  );
}

/// "Counts as": spending, income, or money that only moves and which way.
List<Widget> _lookCountsAs({
  required TxType type,
  required bool isTransfer,
  required void Function(TxType type, bool isTransfer) onPick,
}) => [
  const LookHeading(title: 'Counts as'),
  LookChoices(key: const ValueKey('category-direction'), [
    LookChip(
      'Spending',
      on: !isTransfer && type == TxType.expense,
      onTap: () => onPick(TxType.expense, false),
    ),
    LookChip(
      'Income',
      on: !isTransfer && type == TxType.income,
      onTap: () => onPick(TxType.income, false),
    ),
    LookChip('Only moves', on: isTransfer, onTap: () => onPick(type, true)),
  ]),
  if (isTransfer) ...[
    const SizedBox(height: 6),
    LookChoices(key: const ValueKey('category-transfer'), [
      LookChip(
        'Money goes out',
        on: type == TxType.expense,
        onTap: () => onPick(TxType.expense, true),
      ),
      LookChip(
        'Money comes in',
        on: type == TxType.income,
        onTap: () => onPick(TxType.income, true),
      ),
    ]),
  ],
  LookNote(
    isTransfer
        ? 'Left out of income, spending, the monthly budget and budgets for '
              'all spending. Money going out still counts in a budget that '
              'picks this category, and in its group.'
        : 'Changing this changes every payment in the category. One turned '
              'into income leaves its group and its budgets.',
  ),
];

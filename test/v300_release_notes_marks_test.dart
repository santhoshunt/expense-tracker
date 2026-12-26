import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/services/update_service.dart';

/// Struck-out text and escaped marks in a release's text, as the update page
/// shows them.
void main() {
  List<String> lines(String md) =>
      UpdateService.noteLines(UpdateService.plainNotes(md));

  for (final (md, shown) in const [
    // Struck out.
    ('- ~~Old~~ new', 'Old new'),
    ('- ~Old~ new', 'Old new'),
    ('- **~~Old~~** new', 'Old new'),
    ('- ~~**Old** one~~ new', 'Old one new'),
    ('- About ~5 to ~10 ms, in ~/notes', 'About ~5 to ~10 ms, in ~/notes'),
    // Escaped: the mark shows, the backslash does not, and it marks nothing.
    (r'- 2 \* 3 and a\_b', '2 * 3 and a_b'),
    (r'- \*Not slanted\*', '*Not slanted*'),
    (r'- \*\*Not bold\*\*', '**Not bold**'),
    (
      r'- \_Not slanted\_ and \~\~not struck\~\~',
      '_Not slanted_ and ~~not struck~~',
    ),
    (r'- **Bold with a \* star**', 'Bold with a * star'),
    (r'- *Slanted \* star*', 'Slanted * star'),
    (r'- \[Not a link\](here)', '[Not a link](here)'),
    (r'\- Not a list item', '- Not a list item'),
    (r'\# Not a heading', '# Not a heading'),
    (r'- C:\\Notes and a\b', r'C:\Notes and a\b'),
  ]) {
    test(md, () => expect(lines(md), [shown]));
  }

  test('in a table too', () {
    expect(lines('| A | B |\n|---|---|\n| ~~x~~ \\* | a \\| b |'), [
      'A, B',
      'x *, a | b',
    ]);
  });
}

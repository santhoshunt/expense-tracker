import 'dart:ui' show Color;

import '../models/spend_budget.dart';
import '../models/transaction.dart';
import 'look_colors.dart';

/// The monthly budget's colour, and that of a budget over everything.
const Color kAllBudgetColor = Color(0xFFA7A5FF);

/// A budget's colour on its bar: its category's when it counts only some.
Color budgetBlock(SpendBudget b) => b.range != null
    ? const Color(0xFF7FC0FA)
    : b.mode == BudgetMode.include && b.categoryIds.isNotEmpty
    ? blockColor(
        categoryById(b.categoryIds.first, fallbackType: TxType.expense).color,
      )
    : kAllBudgetColor;

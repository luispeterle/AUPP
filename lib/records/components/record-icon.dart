import 'package:aupp/components/category_icon_circle.dart';
import 'package:aupp/models/record.dart';
import 'package:aupp/records/investment-look.dart';
import 'package:aupp/records/merchant-brands.dart';
import 'package:aupp/services/category-hierarchy.dart';
import 'package:flutter/material.dart';

/// A record's icon outside the Extrato, in the same order: the store's
/// logo, else the investment's, else the category.
class RecordIcon extends StatelessWidget {
  final Record record;
  final double size;
  final IconData? badgeIcon;
  final Color? badgeColor;

  const RecordIcon(
    this.record, {
    super.key,
    this.size = 36,
    this.badgeIcon,
    this.badgeColor,
  });

  @override
  Widget build(BuildContext context) {
    final look = CategoryHierarchy.iconOf(record.category);
    return CategoryIconCircle(
      circleSize: size,
      mainIconSize: size / 2,
      overlayIconSize: size * 13 / 36,
      imageAsset:
          MerchantBrands.of(record)?.asset ?? InvestmentLook.logoOf(record),
      iconEmoji: look?.iconEmoji,
      iconDataFromDefaultIconSet: look?.icon ?? Icons.swap_horiz,
      backgroundColor: look?.color,
      badgeIcon: badgeIcon,
      badgeColor: badgeColor,
    );
  }
}

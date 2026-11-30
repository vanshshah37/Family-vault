import 'package:flutter/material.dart';

import 'form_definitions.dart';

/// A category's stored ID, display label, and icon.
class CategoryItem {
  const CategoryItem({
    required this.icon,
    required this.label,
    String? id,
  }) : id = id ?? label;

  final IconData icon;
  final String label;
  final String id;
}

/// Shared by the dashboard, search, and the entry wizard.
const List<CategoryItem> kCategories = [
  CategoryItem(
    icon: Icons.person_rounded,
    id: kPersonalInfoCategory,
    label: 'Personal Info',
  ),
  CategoryItem(icon: Icons.key_rounded, label: kPersonalAccountsCategory),
  CategoryItem(icon: Icons.business_rounded, label: 'Corporate'),
  CategoryItem(icon: Icons.show_chart_rounded, label: 'Share Market'),
  CategoryItem(icon: Icons.groups_rounded, label: 'Joint'),
  CategoryItem(icon: Icons.folder_rounded, label: 'Documents'),
  CategoryItem(icon: Icons.info_rounded, label: 'Information'),
];

String categoryDisplayLabel(String id) {
  for (final category in kCategories) {
    if (category.id == id) return category.label;
  }
  return id;
}

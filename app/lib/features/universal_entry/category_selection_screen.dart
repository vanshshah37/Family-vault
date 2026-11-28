import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../core/constants/categories.dart';
import '../../utils/member_display_name.dart';
import '../../widgets/category_card.dart';
import 'owner_selection_screen.dart';
import 'dynamic_entry_screen.dart';

/// Category Selection — second step of the Universal Entry wizard.
///
/// Reuses the existing [CategoryCard] widget and the shared [kCategories]
/// list used by the Dashboard. Only Joint entries need owner selection.
class CategorySelectionScreen extends StatelessWidget {
  const CategorySelectionScreen({super.key, required this.vaultId});

  final String vaultId;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Select Category')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: GridView.builder(
          itemCount: kCategories.length,
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 200,
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            childAspectRatio: 1.1,
          ),
          itemBuilder: (context, index) {
            final category = kCategories[index];
            return CategoryCard(
              icon: category.icon,
              label: category.label,
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => category.label == 'Joint'
                        ? OwnerSelectionScreen(
                            category: category.label,
                            vaultId: vaultId,
                          )
                        : DynamicEntryScreen(
                            category: category.label,
                            owner: memberDisplayName(
                              FirebaseAuth.instance.currentUser?.displayName,
                            ),
                            vaultId: vaultId,
                          ),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}

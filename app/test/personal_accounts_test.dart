import 'package:family_vault/core/constants/form_definitions.dart';
import 'package:family_vault/core/models/entry_value.dart';
import 'package:family_vault/features/universal_entry/dynamic_entry_screen.dart';
import 'package:family_vault/models/entry.dart';
import 'package:family_vault/widgets/password_form_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the stored Personal category opens as Personal Info',
      (tester) async {
    final legacyEntry = Entry.create(
      vaultId: 'test-vault',
      category: 'Personal',
      owner: 'Test owner',
      values: {'Name': 'Test person'},
    );

    await tester.pumpWidget(MaterialApp(
      home: DynamicEntryScreen(
        category: legacyEntry.category,
        owner: legacyEntry.owner,
        vaultId: legacyEntry.vaultId,
        initialValues: const {'Name': 'Test person'},
      ),
    ));

    expect(find.text('Personal Info'), findsOneWidget);
    expect(find.text('Test person'), findsOneWidget);
    expect(find.byType(PasswordFormField), findsNothing);
  });

  testWidgets('account passwords are masked and submitted exactly as entered',
      (tester) async {
    List<EntryValue>? saved;
    await tester.pumpWidget(MaterialApp(
      home: DynamicEntryScreen(
        category: kPersonalAccountsCategory,
        owner: 'Test owner',
        vaultId: 'test-vault',
        onSubmit: (values) async => saved = values,
      ),
    ));

    final password = find.byType(PasswordFormField);
    final passwordInput = find.descendant(
      of: password,
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(passwordInput).obscureText, isTrue);

    await tester.enterText(
      find.widgetWithText(TextFormField, kPersonalAccountNameField),
      '  Test Website  ',
    );
    const value = '  example password  ';
    await tester.enterText(passwordInput, value);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final fields = {for (final field in saved!) field.field: field.value};
    expect(fields[kPersonalAccountNameField], 'Test Website');
    expect(fields['Password'], value);
  });
}

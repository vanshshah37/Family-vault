import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Android uses app buttons so the system keyboard or autofill cannot edit
/// the vault PIN. Desktop keeps ordinary keyboard input.
class VaultPinInput extends StatelessWidget {
  const VaultPinInput({
    super.key,
    required this.controller,
    required this.label,
    required this.onSubmitted,
    this.onChanged,
  });

  final TextEditingController controller;
  final String label;
  final VoidCallback onSubmitted;
  final ValueChanged<String>? onChanged;

  void _replace(String value) {
    controller.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    onChanged?.call(value);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        TextField(
          controller: controller,
          obscureText: true,
          readOnly: Platform.isAndroid,
          enableInteractiveSelection: !Platform.isAndroid,
          autofillHints: null,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType:
              Platform.isAndroid ? TextInputType.none : TextInputType.number,
          textAlign: TextAlign.center,
          maxLength: 8,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(counterText: '', labelText: label),
          onChanged: onChanged,
          onSubmitted: (_) => onSubmitted(),
        ),
        if (Platform.isAndroid)
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller,
            builder: (context, value, _) => Column(
              children: [
                for (final row in const ['123', '456', '789', ' 0⌫'])
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      for (final key in row.split(''))
                        SizedBox(
                          width: 64,
                          height: 48,
                          child: switch (key) {
                            ' ' => const SizedBox.shrink(),
                            '⌫' => IconButton(
                                onPressed: value.text.isEmpty
                                    ? null
                                    : () => _replace(value.text
                                        .substring(0, value.text.length - 1)),
                                icon: const Icon(
                                  Icons.backspace_outlined,
                                  semanticLabel: 'Delete last digit',
                                ),
                              ),
                            _ => TextButton(
                                onPressed: value.text.length >= 8
                                    ? null
                                    : () => _replace(value.text + key),
                                child: Text(key),
                              ),
                          },
                        ),
                    ],
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

import '../models/form_field_definition.dart';

const kPersonalInfoCategory = 'Personal';
const kPersonalAccountsCategory = 'Personal Accounts';
const kPersonalAccountNameField = 'Account Name';

/// Maps each stored category ID to the fields its entry form renders.
const Map<String, List<FormFieldDefinition>> kFormDefinitions = {
  kPersonalInfoCategory: [
    FormFieldDefinition(
      label: 'Name',
      type: FormFieldType.text,
      required: true,
    ),
    FormFieldDefinition(
      label: 'Email',
      type: FormFieldType.text,
      validationType: ValidationType.email,
    ),
    FormFieldDefinition(
      label: 'Phone',
      type: FormFieldType.number,
      validationType: ValidationType.digitsOnly,
    ),
    FormFieldDefinition(label: 'Address', type: FormFieldType.multiline),
    FormFieldDefinition(label: 'Date of Birth', type: FormFieldType.date),
    FormFieldDefinition(label: 'Alternate Contact', type: FormFieldType.text),
    FormFieldDefinition(label: 'Notes', type: FormFieldType.multiline),
  ],
  kPersonalAccountsCategory: [
    FormFieldDefinition(
      label: kPersonalAccountNameField,
      type: FormFieldType.text,
      required: true,
      isSearchable: true,
    ),
    FormFieldDefinition(
      label: 'Login URL',
      type: FormFieldType.text,
      isSearchable: true,
    ),
    FormFieldDefinition(
      label: 'Username or Email',
      type: FormFieldType.text,
      isUsername: true,
      isSearchable: true,
    ),
    FormFieldDefinition(
      label: 'Password',
      type: FormFieldType.text,
      isPassword: true,
    ),
    FormFieldDefinition(
      label: 'Notes',
      type: FormFieldType.multiline,
      isSearchable: true,
    ),
  ],
  'Corporate': [
    FormFieldDefinition(
      label: 'Company Name',
      type: FormFieldType.text,
      required: true,
    ),
    FormFieldDefinition(label: 'GST Number', type: FormFieldType.text),
    FormFieldDefinition(
      label: 'Registration Number',
      type: FormFieldType.text,
    ),
    FormFieldDefinition(
        label: 'Registered Address', type: FormFieldType.multiline),
    FormFieldDefinition(label: 'Contact Name', type: FormFieldType.text),
    FormFieldDefinition(
        label: 'Official Email',
        type: FormFieldType.text,
        validationType: ValidationType.email),
    FormFieldDefinition(label: 'Official Phone', type: FormFieldType.text),
    FormFieldDefinition(label: 'Website', type: FormFieldType.text),
    FormFieldDefinition(label: 'Notes', type: FormFieldType.multiline),
  ],
  'Share Market': [
    FormFieldDefinition(
      label: 'Broker',
      type: FormFieldType.text,
      required: true,
    ),
    FormFieldDefinition(label: 'Demat Number', type: FormFieldType.text),
    FormFieldDefinition(label: 'Trading Account', type: FormFieldType.text),
    FormFieldDefinition(label: 'Client ID', type: FormFieldType.text),
    FormFieldDefinition(label: 'Registered Email', type: FormFieldType.text),
    FormFieldDefinition(label: 'Registered Mobile', type: FormFieldType.text),
    // --- Phase 12: login fields for the broker's online portal ---
    FormFieldDefinition(
      label: 'Website',
      type: FormFieldType.text,
      isSearchable: true,
    ),
    FormFieldDefinition(
      label: 'Username',
      type: FormFieldType.text,
      isUsername: true,
      isSearchable: true,
    ),
    FormFieldDefinition(
      label: 'Password',
      type: FormFieldType.text,
      isPassword: true,
    ),
    FormFieldDefinition(
      label: 'Notes',
      type: FormFieldType.multiline,
      isSearchable: true,
    ),
  ],
  'Joint': [
    FormFieldDefinition(
      label: 'Primary Holder',
      type: FormFieldType.text,
      required: true,
    ),
    FormFieldDefinition(
      label: 'Secondary Holder',
      type: FormFieldType.text,
      required: true,
    ),
    FormFieldDefinition(label: 'Relationship', type: FormFieldType.text),
    FormFieldDefinition(label: 'Bank Name', type: FormFieldType.text),
    FormFieldDefinition(label: 'Account Number', type: FormFieldType.text),
    FormFieldDefinition(label: 'Account Type', type: FormFieldType.text),
    FormFieldDefinition(label: 'Branch', type: FormFieldType.text),
    FormFieldDefinition(label: 'IFSC', type: FormFieldType.text),
    FormFieldDefinition(label: 'Website', type: FormFieldType.text),
    FormFieldDefinition(
        label: 'Username', type: FormFieldType.text, isUsername: true),
    FormFieldDefinition(
        label: 'Password', type: FormFieldType.text, isPassword: true),
    FormFieldDefinition(label: 'Notes', type: FormFieldType.multiline),
  ],
  'Documents': [
    FormFieldDefinition(
      label: 'Document Name',
      type: FormFieldType.text,
      required: true,
    ),
    FormFieldDefinition(label: 'Document Type', type: FormFieldType.text),
    FormFieldDefinition(label: 'Issue Date', type: FormFieldType.date),
    FormFieldDefinition(label: 'Document Number', type: FormFieldType.text),
    FormFieldDefinition(label: 'Notes', type: FormFieldType.multiline),
  ],
  'Information': [
    FormFieldDefinition(
      label: 'Title',
      type: FormFieldType.text,
      required: true,
    ),
    FormFieldDefinition(label: 'Description', type: FormFieldType.multiline),
    FormFieldDefinition(label: 'Reference Link', type: FormFieldType.text),
  ],
};

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/services/entity_photos.dart';
import '../../../../core/widgets/company_documents_box.dart';
import '../../../../core/widgets/fit_to_text.dart';
import '../../../../core/widgets/mini_photo.dart';
import '../../../clients/presentation/providers/clients_provider.dart';
import '../../../auth/presentation/providers/auth_provider.dart';
import '../../../delivery_challans/presentation/providers/delivery_challan_provider.dart';
import '../../domain/part_code.dart';
import '../../domain/part_name.dart';
import 'deal_message_dialog.dart';
import '../../../clients/presentation/widgets/company_view_dialog.dart';
import 'package:provider/provider.dart';
import '../../../../core/widgets/pick_or_type_field.dart';
import '../../../../core/widgets/searchable_select.dart';
import '../../../../sheet/column_option.dart';
import '../../../clients/presentation/widgets/designation_field.dart'
    show kDesignationSuggestions;
import '../../../../sheet/item_master_controller.dart';
import '../../../../sheet/sheet_binding.dart';
import '../../../../sheet/sheet_controller.dart';
import '../../../../sheet/sheet_draft.dart';
import '../../../../sheet/sheet_style.dart';
import '../../../../sheet/widgets/sheet_save_button.dart';
import '../../../../sheet/widgets/sheet_step.dart';
import 'package:core_erp/core/theme/soft_erp_theme.dart';

/// The Client section as an ordinary form: the deal (company,
/// quotation, when it was recorded) and the people at that company, each a
/// line of normal text fields with a "dealt with" tick.
///
/// A view only. Every edit lands on the same drafts the sheet cells used —
/// `clientVendorController` for the deal, `peopleController` for the people —
/// so saving, flushing people to the company and ticking are unchanged.
///
/// It replaced the spreadsheet cells, which ate keystrokes here: each rebuild
/// re-selected the cell's text, so typing 85000 left "0". This form owns its
/// text controllers and only copies a draft's text into a field the field is
/// not being typed into, so a rebuild can never take a character back.
class DealPeopleForm extends StatefulWidget {
  const DealPeopleForm({
    super.key,
    required this.controller,
    this.lineKey,
    this.partSaved = false,
    this.onSaveDeal,
    this.recordedAt,
    this.flow,
    this.leading,
  });

  final ItemMasterController controller;

  /// First on the deal's line, level with its boxes: the host's "Developed
  /// for an external party" tick.
  final Widget? leading;

  /// The sheet line (the part) the deal is shown for.
  final Object? lineKey;

  /// Whether the part exists yet. Before it does, the deal is saved with the
  /// part row; after, the deal line has its own Save and Edit.
  final bool partSaved;

  /// Writes the deal (company, quotation, ticks) on the saved part. True when
  /// it landed.
  final Future<bool> Function()? onSaveDeal;

  /// When the saved part's deal was recorded, or null when it has not been.
  final DateTime? recordedAt;

  /// The keyboard's order of the screen's steps: the company line is one,
  /// each person another.
  final SheetFlow? flow;

  /// The company line's step id.
  static const Object companyStep = 'company';

  /// A person row's step id.
  static Object personStep(Object rowKey) => ('person', rowKey);

  @override
  State<DealPeopleForm> createState() => _DealPeopleFormState();
}

class _DealPeopleFormState extends State<DealPeopleForm> {
  final Map<String, TextEditingController> _texts = {};
  final Map<String, FocusNode> _focus = {};

  /// The deal line is open for editing. A saved part's deal opens with its
  /// Edit and closes again with its Save — and closes on another part's line:
  /// that part's saved deal opens closed, not left open by this one's Edit.
  bool _dealEditing = false;

  @override
  void didUpdateWidget(covariant DealPeopleForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.lineKey != widget.lineKey) _dealEditing = false;
  }

  bool _savingDeal = false;

  /// A company just added from the dropdown, in case the pickers have not
  /// caught up by the time it is picked.
  Party? _created;

  SheetController get _deal => widget.controller.clientVendorController;

  /// A saved deal is closed until its Edit. One changed and not saved yet is
  /// not "saved": a company picked after the part was saved used to close at
  /// once, so its quotation could not be typed and its Save never came.
  bool get _dealLocked =>
      widget.partSaved &&
      !_dealEditing &&
      widget.controller.dealPartyId != null &&
      !_deal.draft.isDirtySinceSave;

  /// Designations people at any company were given before, then the usual
  /// ones nobody has used yet — so "Purchase Head" is typed once and picked
  /// after that, and is not spelt three ways across the client list.
  List<String> _designations() {
    final seen = <String>{};
    return [
      for (final value in [
        for (final contact in _people.contacts) contact.designation ?? '',
        ...kDesignationSuggestions,
      ])
        if (value.trim().isNotEmpty && seen.add(value.trim().toLowerCase()))
          value.trim(),
    ];
  }

  SheetController get _people => widget.controller.peopleController;

  @override
  void dispose() {
    for (final c in _texts.values) {
      c.dispose();
    }
    for (final f in _focus.values) {
      f.dispose();
    }
    super.dispose();
  }

  /// The field for [key], showing [draftText] unless it is being typed into —
  /// then the field is the truth and the draft follows it.
  TextEditingController _field(String key, String draftText) {
    final controller = _texts.putIfAbsent(
      key,
      () => TextEditingController(text: draftText),
    );
    final focus = _focus.putIfAbsent(key, FocusNode.new);
    if (!focus.hasFocus && controller.text != draftText) {
      controller.text = draftText;
    }
    return controller;
  }

  int? _column(SheetController sheet, String binds) =>
      sheet.sheetDef.columnBoundTo(binds)?.id;

  String _text(SheetController sheet, String binds, {int? row}) {
    final id = _column(sheet, binds);
    if (id == null) return '';
    final value = (row == null ? sheet.draft : sheet.draftAt(row)).get(id);
    return value?.textValue ?? value?.optionLabel ?? '';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.controller, _deal]),
      builder: (context, _) {
        final hasCompany = widget.controller.dealPartyId != null;
        final partyId = widget.controller.dealPartyId;
        // The company's photo in the column at the right, as the part's is on
        // its line (user, 2026-11-24). Kept on the company: every part for
        // it shows the same one.
        final photo = MiniPhoto.isAvailable(context)
            ? SheetStep.noTab(
                MiniPhoto(
                  owner: PhotoOwner.client,
                  id: partyId?.toString(),
                  size: 132,
                  label: 'Company photo',
                  what: 'company photo',
                  // The logo set on the Clients screen, until one is uploaded here.
                  fallbackUrl: _companyLogo(partyId),
                  disabledReason: 'Pick the company first to add its photo',
                ),
              )
            : null;
        final content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _dealRow(),
            const SizedBox(height: 18),
            Tooltip(
              message: hasCompany ? '' : 'Pick a company first',
              child: IgnorePointer(
                ignoring: !hasCompany,
                // Nor reachable by Tab: there is nobody to type in yet.
                child: ExcludeFocus(
                  excluding: !hasCompany,
                  child: Opacity(
                    opacity: hasCompany ? 1 : 0.45,
                    child: _peopleList(hasCompany),
                  ),
                ),
              ),
            ),
          ],
        );
        // The company's own papers — kept on the company, so every part for
        // it shows the same ones, and its view lists them too. Under the
        // people. Added with the mouse; Tab goes on past them.
        final documents = SizedBox(
          key: const ValueKey<String>('deal_documents'),
          width: double.infinity,
          child: SheetStep.noTab(
            CompanyDocumentsBox(
              owner: PhotoOwner.client,
              id: widget.controller.dealPartyId?.toString(),
              compact: true,
              disabledReason: 'Pick the company first to keep its documents',
              note: widget.controller.dealPartyName.trim().isEmpty
                  ? null
                  : 'for ${widget.controller.dealPartyName.trim()}',
            ),
          ),
        );
        // Edit / Save Company in the card's bottom-right corner, level with
        // Documents (owner, 2026-11-25, marked on the screen), at the sheet's
        // save column — the same right edge as Save Part.
        final actions = SheetStep.noTab(
          SheetSaveRow(children: [_dealAction(_dealLocked)]),
        );
        final top = photo == null
            ? content
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: content),
                  const SizedBox(width: 16),
                  photo,
                ],
              );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            top,
            const SizedBox(height: 18),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(child: documents),
                const SizedBox(width: 16),
                actions,
              ],
            ),
          ],
        );
      },
    );
  }

  // --- the deal --------------------------------------------------------------

  String? _companyLogo(int? partyId) {
    if (partyId == null) return null;
    try {
      final clients = Provider.of<ClientsProvider>(context, listen: false);
      for (final client in clients.clients) {
        if (client.id == partyId) return client.logoUrl;
      }
    } on ProviderNotFoundException {
      return null;
    }
    return null;
  }

  Widget _dealRow() {
    final partyColumn = _column(_deal, SheetBindsTo.developedForParty);
    final quotationColumn = _column(_deal, SheetBindsTo.developedForQuotation);
    final partyId = widget.controller.dealPartyId;
    final quotation = _field(
      'deal:quotation',
      _text(_deal, SheetBindsTo.developedForQuotation),
    );

    // Before the part exists everything is open; after, a chosen deal is
    // closed until its Edit.
    final dealLocked = _dealLocked;

    // The stamp the saved part carries. The deal row's own date cells were
    // filled only by the old whole-sheet save, so a saved deal read "Set on
    // save" for good.

    // One line: the host's tick, the fields, then when it was recorded, its
    // Edit and the way to the company — level with the boxes.
    return Wrap(
      spacing: 16,
      runSpacing: 12,
      crossAxisAlignment: WrapCrossAlignment.start,
      children: [
        if (widget.leading != null)
          Padding(
            padding: const EdgeInsets.only(top: _boxTop),
            child: widget.leading,
          ),
        _companyStep(
          dealLocked,
          Wrap(
            spacing: 12,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.start,
            children: [
              SheetStyle.labelled(
                label: 'Company',
                child: FitToText(
                  dropdown: true,
                  heading: 'Company',
                  texts: [widget.controller.dealPartyName],
                  minWidth: 160,
                  chrome: 84, // padding, the arrow (48), the border
                  child: SearchableSelectField<int>(
                    key: const ValueKey<String>('deal_company'),
                    tapTargetKey: const ValueKey<String>('deal_company_tap'),
                    value: partyId,
                    fieldEnabled: !dealLocked,
                    dialogTitle: 'Company',
                    searchHintText: 'Search companies',
                    options: [
                      for (final party in _deal.parties)
                        SearchableSelectOption<int>(
                          value: party.id,
                          label: party.name,
                        ),
                    ],
                    decoration: SheetStyle.field(),
                    // A part for a new customer should not need a trip to the
                    // Clients screen. A name the master already has is that company.
                    canCreateOption: (query, _) {
                      final wanted = query.trim().toLowerCase();
                      return wanted.isNotEmpty &&
                          !_deal.parties.any(
                            (p) => p.name.trim().toLowerCase() == wanted,
                          );
                    },
                    createOptionLabelBuilder: (query) =>
                        'Add company “${query.trim()}”',
                    onCreateOption: (query) async {
                      final party = await widget.controller.addParty(query);
                      if (party == null) return null;
                      _created = party;
                      return SearchableSelectOption<int>(
                        value: party.id,
                        label: party.name,
                      );
                    },
                    onChanged: (id) {
                      if (partyColumn == null) return;
                      final party =
                          _deal.parties.where((p) => p.id == id).firstOrNull ??
                          (_created?.id == id ? _created : null);
                      _deal.updateValue(
                        partyColumn,
                        party == null
                            ? CellValue(columnId: partyColumn)
                            : CellValue(
                                columnId: partyColumn,
                                refId: party.id,
                                optionLabel: party.name,
                              ),
                      );
                    },
                  ),
                ),
              ),
              SheetStyle.labelled(
                label: 'Quotation (₹)',
                child: FitToText(
                  controller: quotation,
                  heading: 'Quotation (₹)',
                  texts: const ['One figure for the part'],
                  helper: 'One figure for the part',
                  minWidth: 140,
                  child: TextField(
                    key: const ValueKey<String>('deal_quotation'),
                    controller: quotation,
                    focusNode: _focus['deal:quotation'],
                    readOnly: dealLocked,
                    // Paise allowed, letters not — "12.50" is a quotation, and the
                    // sheet used to keep only its digits and store ₹1250.
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp(r'[0-9.,₹ ]')),
                    ],
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                    decoration: SheetStyle.field(
                      helper: 'One figure for the part',
                      error: quotationColumn == null
                          ? null
                          : _deal.errors[quotationColumn]?.message,
                    ),
                    onChanged: (text) {
                      if (quotationColumn != null) {
                        _deal.updateTextValue(quotationColumn, text);
                      }
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: _boxTop),
          child: SheetStep.noTab(
            Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (partyId != null)
                  TextButton.icon(
                    key: const ValueKey<String>('deal_view_company'),
                    onPressed: () => CompanyView.openClient(context, partyId),
                    icon: const Icon(Icons.business_outlined, size: 18),
                    label: const Text(
                      'View company',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// The company line as one keyboard step: Company, Quotation, then "Save
  /// Gold Medal?".
  Widget _companyStep(bool locked, Widget fields) => SheetStep(
    flow: widget.flow,
    id: DealPeopleForm.companyStep,
    actions: SheetStepActions(
      title: () {
        final name = widget.controller.dealPartyName.trim();
        return name.isEmpty ? 'Save the company?' : 'Save $name?';
      },
      isDirty: () =>
          widget.controller.isExternal && _deal.draft.isDirtySinceSave,
      blockedReason: _dealBlockedReason,
      save: _saveDealNow,
      discard: () {
        widget.controller.discardDeal();
        setState(() => _dealEditing = false);
      },
      isLocked: () => locked,
      unlock: () => setState(() => _dealEditing = true),
    ),
    child: fields,
  );

  /// Why the company line cannot be saved now, or null.
  ///
  /// Enabled only when the save would land: a company, a valid quotation,
  /// and a part row with every required cell filled. The row's REAL errors,
  /// not the drawn ones — an untouched empty Group is not drawn red yet, and
  /// read from those this enabled a Save that then failed.
  String? _dealBlockedReason() {
    final sheet = widget.controller.groupItemController;
    final partyId = widget.controller.dealPartyId;
    final quotationCol = _column(_deal, SheetBindsTo.developedForQuotation);
    final quotationError = quotationCol == null
        ? null
        : _deal.errors[quotationCol];
    final activeRow = widget.controller.dealRow ?? sheet.row;
    if (partyId == null) return 'Pick a company first';
    if (sheet.isRowBlank(activeRow)) return 'Type the part name first';
    final partErrors = sheet.errorsForRow(activeRow);
    if (partErrors.isNotEmpty) return partErrors.values.first.message;
    if (quotationError != null) return quotationError.message;
    if (_savingDeal || widget.controller.isSavingNow) return 'Saving…';
    if (widget.onSaveDeal == null) return 'Save the part from its row';
    return null;
  }

  /// Saves the company line, as its Save does.
  Future<bool> _saveDealNow() async {
    final save = widget.onSaveDeal;
    if (save == null) return false;
    setState(() => _savingDeal = true);
    final ok = await save();
    if (!mounted) return ok;
    setState(() {
      _savingDeal = false;
      if (ok) _dealEditing = false;
    });
    return ok;
  }

  /// The Save Company button: saves, then the keyboard goes on to the next
  /// entry as it does after the "Save X?" prompt.
  Future<bool> _clickedSaveDeal() {
    final flow = widget.flow;
    if (flow == null) return _saveDealNow();
    return flow.clickedSave(DealPeopleForm.companyStep, _saveDealNow);
  }

  /// The company's ONE Save (user, 2026-11-25: "just give one button to
  /// save whole company at once"): the quotation, who it was dealt with and
  /// every person typed or changed below, together. The people's own Save
  /// contact buttons are gone. A saved company line shows its Edit; it shows
  /// this Save beside it too when a person waits to be saved, so a person
  /// added later is never left with no way to save them.
  Widget _dealAction(bool locked) {
    final edit = SheetActionButton(
      buttonKey: const ValueKey<String>('deal_edit'),
      label: 'Edit',
      icon: Icons.edit_outlined,
      onPressed: () => setState(() => _dealEditing = true),
    );
    if (locked && !widget.controller.peopleUnsaved) return edit;
    final save = _saveCompanyButton();
    if (!locked) return save;
    return Wrap(spacing: 12, children: [edit, save]);
  }

  Widget _saveCompanyButton() {
    final why = _dealBlockedReason();
    final isSaving = _savingDeal || widget.controller.isSavingNow;
    final canSave = why == null;
    final tooltipMessage =
        why ??
        'Saves the company with the part: the quotation, who it was dealt '
            'with, and everyone below (Ctrl+S)';

    return SheetSaveButton(
      buttonKey: const ValueKey<String>('deal_save'),
      label: 'Save Company',
      tooltip: tooltipMessage,
      isLoading: isSaving,
      onPressed: canSave ? () => unawaited(_clickedSaveDeal()) : null,
    );
  }

  // --- the people ------------------------------------------------------------

  Widget _peopleList(bool hasCompany) {
    final company = widget.controller.dealPartyName;
    final rows = _people.rowCount;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          hasCompany ? 'People at $company' : 'People',
          style: SheetStyle.subHeading,
        ),
        const SizedBox(height: 2),
        Text(
          'Everyone you deal with there. Tick whoever this part’s deal was done with.',
          style: SheetStyle.hint,
        ),
        const SizedBox(height: 10),
        for (var row = 0; row < rows; row += 1) ...[
          _personStep(row, _personRow(row)),
          const SizedBox(height: 10),
        ],
        SheetStep.noTab(
          TextButton.icon(
            key: const ValueKey<String>('deal_add_person'),
            onPressed: () => _people.addRow(),
            icon: const Icon(Icons.person_add_alt_1_outlined, size: 18),
            label: const Text('Add person', style: TextStyle(fontSize: 14)),
          ),
        ),
      ],
    );
  }

  /// A person as one keyboard step: Name, Designation, Contact No, Email
  /// ID, then "Save this contact?". Ctrl+Enter saves and opens the next
  /// person.
  Widget _personStep(int row, Widget fields) {
    final rowKey = _people.draftAt(row).rowKey;
    int at() => _people.indexOfRowKey(rowKey);
    // One save for the whole company: the line's prompt saves it all, as the
    // company's button does. Before the part exists there is no company save
    // yet (the part row's Save carries the people), so the person alone.
    bool wholeCompany() => widget.onSaveDeal != null;
    Future<bool> save() async {
      if (wholeCompany()) return _saveDealNow();
      final i = at();
      return i >= 0 && await widget.controller.savePersonRow(i);
    }

    return SheetStep(
      key: ValueKey<Object>(('person_step', rowKey)),
      flow: widget.flow,
      id: DealPeopleForm.personStep(rowKey),
      actions: SheetStepActions(
        title: () {
          if (wholeCompany()) {
            final company = widget.controller.dealPartyName.trim();
            return company.isEmpty ? 'Save the company?' : 'Save $company?';
          }
          final i = at();
          final name = i < 0
              ? ''
              : _text(_people, SheetBindsTo.personName, row: i).trim();
          return name.isEmpty ? 'Save this contact?' : 'Save $name?';
        },
        isDirty: () {
          final i = at();
          if (i < 0 || _people.isRowLocked(i) || _people.isRowBlank(i)) {
            return false;
          }
          final draft = _people.draftAt(i);
          return draft.entityId == null || draft.isDirtySinceSave;
        },
        blockedReason: () {
          final i = at();
          if (widget.controller.dealPartyId == null) {
            return 'Pick a company first';
          }
          if (i >= 0) {
            final errors = _people.errorsForRow(i);
            if (errors.isNotEmpty) return errors.values.first.message;
          }
          return wholeCompany() ? _dealBlockedReason() : null;
        },
        save: save,
        discard: () {
          final i = at();
          if (i >= 0) widget.controller.discardPersonRow(i);
        },
        saveAndAddAnother: () async {
          if (!await save()) return;
          final added = _people.addRow();
          final key = _people.draftAt(added).rowKey;
          widget.flow?.focusStep(DealPeopleForm.personStep(key));
        },
        isLocked: () {
          final i = at();
          return i >= 0 && _people.isRowLocked(i);
        },
        unlock: () {
          final i = at();
          if (i >= 0) _people.setRowLocked(i, false);
        },
      ),
      child: fields,
    );
  }

  Widget _personRow(int row) {
    final draft = _people.draftAt(row);
    final saved = draft.entityId != null;
    final errors = _people.errorsForRow(row);
    final tickColumn = _column(_people, SheetBindsTo.personDealtWith);
    final ticked = tickColumn != null && draft.get(tickColumn)?.intValue == 1;
    // The person's details are the company's record: closed once saved, opened
    // with the row's Edit. The tick belongs to the DEAL, so it follows the
    // deal line's lock, not the person's.
    final locked = _people.isRowLocked(row);
    final dealLocked = _dealLocked;
    final blank = _people.isRowBlank(row);

    Widget field(
      String binds,
      String label, {
      TextInputType? keyboard,
      double min = 150,
      List<String>? options,
    }) {
      final column = _column(_people, binds);
      final key = 'person:$row:$binds';
      final text = _field(key, _text(_people, binds, row: row));
      if (options != null) {
        // A dropdown of what was said before. It writes through the same
        // draft the text field does, so saving is unchanged.
        return SheetStyle.labelled(
          label: label,
          child: FitToText(
            dropdown: true,
            controller: text,
            heading: label,
            minWidth: min,
            chrome: 84, // padding, the arrow (48), the border
            child: PickOrTypeField(
              fieldKey: ValueKey<String>('deal_person_${row}_$binds'),
              controller: text,
              label: label,
              floatLabel: false,
              options: options,
              enabled: !locked,
              errorText: column == null ? null : errors[column]?.message,
              decoration: SheetStyle.field(),
              onChanged: () {
                if (column != null) {
                  _people.updateTextValue(column, text.text, row: row);
                }
              },
            ),
          ),
        );
      }
      return SheetStyle.labelled(
        label: label,
        child: FitToText(
          controller: text,
          heading: label,
          minWidth: min,
          child: TextField(
            key: ValueKey<String>('deal_person_${row}_$binds'),
            controller: text,
            focusNode: _focus[key],
            readOnly: locked,
            keyboardType: keyboard,
            style: const TextStyle(fontSize: 14),
            decoration: SheetStyle.field(
              error: column == null ? null : errors[column]?.message,
            ),
            onChanged: (value) {
              if (column != null) {
                _people.updateTextValue(column, value, row: row);
              }
            },
          ),
        ),
      );
    }

    // Headings level along the top; what has no heading — the photo, the
    // buttons, the × — is moved down to sit beside the boxes.
    return Wrap(
      spacing: 10,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.start,
      children: [
        SheetStep.noTab(
          Padding(
            padding: const EdgeInsets.only(top: _boxTop),
            child: MiniPhoto(
              owner: PhotoOwner.person,
              id: _people.draftAt(row).entityId?.toString(),
              size: 40,
              what: 'photo',
              disabledReason: 'Save this person first to add a photo',
            ),
          ),
        ),
        // Ticked with the mouse (or Space once clicked): Tab goes Name,
        // Designation, Contact No, Email ID.
        SheetStep.noTab(
          SheetStyle.labelled(
            label: 'Dealt with',
            child: SizedBox(
              height: 40,
              child: Tooltip(
                message: dealLocked
                    ? 'Edit the company line to change who it was dealt with'
                    : 'Dealt with on this part',
                child: Checkbox(
                  key: ValueKey<String>('deal_person_${row}_tick'),
                  value: ticked,
                  onChanged: tickColumn == null || dealLocked
                      ? null
                      : (value) => _people.updateValue(
                          tickColumn,
                          value == true
                              ? CellValue(columnId: tickColumn, intValue: 1)
                              : CellValue(columnId: tickColumn),
                          row: row,
                        ),
                ),
              ),
            ),
          ),
        ),
        field(SheetBindsTo.personName, 'Name', min: 180),
        field(
          SheetBindsTo.personDesignation,
          'Designation',
          min: 170,
          options: _designations(),
        ),
        field(
          SheetBindsTo.personPhone,
          'Contact No',
          keyboard: TextInputType.phone,
        ),
        field(
          SheetBindsTo.personEmail,
          'Email ID',
          keyboard: TextInputType.emailAddress,
          min: 200,
        ),
        // A draft to whoever the deal was done with (owner, 2026-11-25): by
        // email or on WhatsApp. Drawn always, off until they are ticked.
        _beside(
          Tooltip(
            message: ticked
                ? 'Draft an email or WhatsApp message to this person'
                : 'Tick Dealt with to draft a message to this person',
            child: OutlinedButton.icon(
              key: ValueKey<String>('deal_person_${row}_draft'),
              onPressed: ticked ? () => _openDraft(row) : null,
              icon: const Icon(Icons.forward_to_inbox_outlined, size: 18),
              label: const Text('Draft', style: TextStyle(fontSize: 14)),
            ),
          ),
        ),
        if (locked)
          _beside(
            OutlinedButton.icon(
              key: ValueKey<String>('deal_person_${row}_edit'),
              onPressed: () => _people.setRowLocked(row, false),
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: const Text('Edit', style: TextStyle(fontSize: 14)),
            ),
          )
        else if (!blank && (!saved || _people.draftAt(row).isDirtySinceSave))
          // No Save of its own: the company's Save writes every person.
          _beside(
            Tooltip(
              message: 'Saved with the company — use Save company above.',
              child: Container(
                key: ValueKey<String>('deal_person_${row}_unsaved'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: SoftErpTheme.warningBg,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  'Not saved yet',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: SoftErpTheme.warningText,
                  ),
                ),
              ),
            ),
          ),
        _beside(
          Tooltip(
            message: saved
                ? 'Saved people stay on the company’s file — untick instead'
                : 'Remove this row',
            child: IconButton(
              key: ValueKey<String>('deal_person_${row}_remove'),
              onPressed: saved || _people.rowCount <= 1
                  ? null
                  : () => _people.removeRow(row),
              icon: const Icon(Icons.close, size: 18),
            ),
          ),
        ),
      ],
    );
  }

  /// The draft to person [row]: their email and number, the part, its
  /// quotation, and who it is from — the signed-in user and our company.
  void _openDraft(int row) {
    String? read<T>(String? Function(T value) pick) {
      try {
        return pick(Provider.of<T>(context, listen: false));
      } on ProviderNotFoundException {
        return null;
      }
    }

    final part = widget.controller.groupItemController;
    String partCell(String binds) {
      final column = part.sheetDef.columnBoundTo(binds);
      if (column == null) return '';
      final value = part.draft.get(column.id);
      return (value?.optionLabel ?? value?.textValue ?? '').trim();
    }

    final partNo = () {
      final column = part.sheetDef.columnBoundTo(SheetBindsTo.partNo);
      final value = column == null ? null : part.draft.get(column.id);
      return value?.intValue ?? int.tryParse((value?.textValue ?? '').trim());
    }();
    final partNoSuffix = () {
      final column = part.sheetDef.columnBoundTo(SheetBindsTo.partNo);
      final value = column == null ? null : part.draft.get(column.id);
      return parsePartNo(value?.textValue)?.suffix ?? '';
    }();
    final user = read<AuthProvider>((auth) => auth.user?.name);
    final userEmail = read<AuthProvider>((auth) => auth.user?.email);
    final ourCompany = read<DeliveryChallanProvider>(
      (challans) => challans.companyProfile?.companyName,
    );
    DealMessageDialog.open(
      context,
      message: DealMessageContext(
        personName: _text(_people, SheetBindsTo.personName, row: row),
        email: _text(_people, SheetBindsTo.personEmail, row: row),
        phone: _text(_people, SheetBindsTo.personPhone, row: row),
        theirCompany: widget.controller.dealPartyName.trim(),
        partName: partNameWithNo(
          partCell(SheetBindsTo.name),
          partNo,
          partNoSuffix,
        ),
        partCode: partCell(SheetBindsTo.partCode),
        quotation: _text(_deal, SheetBindsTo.developedForQuotation).trim(),
        fromName: user ?? '',
        fromEmail: userEmail ?? '',
        ourCompany: ourCompany ?? '',
      ),
    );
  }

  /// What has no heading, moved down to sit beside the headed boxes — and
  /// left out of Tab: a person's Save, Edit and × are clicked, or answered
  /// in the prompt Tab shows.
  static Widget _beside(Widget child) => SheetStep.noTab(
    Padding(
      padding: const EdgeInsets.only(top: _boxTop),
      child: child,
    ),
  );
}

/// How far a field's box sits below the top of its heading
/// ([SheetStyle.labelled]): what sits beside a headed field is moved down by
/// it to stay level with the box.
const double _boxTop = 30;

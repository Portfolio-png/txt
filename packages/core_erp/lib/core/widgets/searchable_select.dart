import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/soft_erp_theme.dart';
import '../utils/dropdown_intents.dart';
import '../utils/typed_character.dart';

class SearchableSelectOption<T> {
  const SearchableSelectOption({
    required this.value,
    required this.label,
    this.subtitle,
    this.detail,
    this.searchText,
    this.highlightColor,
    this.section,
  });

  final T value;
  final String label;

  /// The heading this row stands under, said once above the first of the
  /// rows that share it. Rows of one section are handed over together.
  final String? section;

  /// A second line under the label — what this row is, beyond its name: a
  /// part's code and stamp, a die's rack, why a row cannot be used.
  ///
  /// Callers used to smuggle this into [searchText], which made it findable
  /// and invisible. It is not searched unless [searchText] says so, because
  /// the two answer different questions.
  final String? subtitle;

  /// A third line, where one under the label cannot say it all. Both may then
  /// run on to a second line, and the row's tip says everything in full.
  final String? detail;
  final String? searchText;
  final Color? highlightColor;

  String get normalizedSearchText => (searchText ?? label).trim().toLowerCase();

  /// Every whitespace-separated term has to appear somewhere in the search
  /// text, in any order. A single contiguous match is the one-term case, so
  /// this only ever widens what matches — "roma 10" finds "Anchor Roma Classic
  /// Socket 10A", which a substring match on the whole query would miss.
  bool matchesQuery(String query) {
    final normalizedQuery = query.trim().toLowerCase();
    if (normalizedQuery.isEmpty) {
      return true;
    }
    final haystack = normalizedSearchText;
    for (final term in normalizedQuery.split(RegExp(r'\s+'))) {
      if (term.isNotEmpty && !haystack.contains(term)) {
        return false;
      }
    }
    return true;
  }
}

/// A way to narrow the list besides searching it: a button under the search
/// box ("Machine") that offers everything the rows have of it. Several narrow
/// it together.
class SearchableSelectFilter<T> {
  const SearchableSelectFilter({
    required this.name,
    required this.of,
    required this.whyNone,
  });

  final String name;

  /// What a row has of it, by id, and what each is called. A row with none is
  /// left out while the filter is on.
  final Map<Object, String> Function(T value) of;

  /// Said by the button, drawn disabled, while no row has any.
  final String whyNone;
}

typedef SearchableSelectCanCreateOption<T> =
    bool Function(String query, List<SearchableSelectOption<T>> options);
typedef SearchableSelectCreateOption<T> =
    Future<SearchableSelectOption<T>?> Function(String query);
typedef SearchableSelectCreateLabelBuilder = String Function(String query);

/// Deletes [option] from wherever the list is kept, answering whether it
/// went. The caller asks first if it wants to; the picker only drops the row.
typedef SearchableSelectDeleteOption<T> =
    Future<bool> Function(SearchableSelectOption<T> option);

/// Why [option] cannot be deleted right now, or null when it can. Its
/// delete button is then drawn disabled with this as the tooltip.
typedef SearchableSelectDeleteBlocked<T> =
    String? Function(SearchableSelectOption<T> option);

/// What an inline panel is given to work with.
///
/// The panel is driven by the picker's own search field — it must not grow a
/// second one. [setQuery] writes back into that field so the panel can offer
/// completions without owning any text state of its own; keeping the text in
/// one place is what stops the two drifting apart.
class SearchableSelectInlinePanel<T> {
  const SearchableSelectInlinePanel({
    required this.query,
    required this.select,
    required this.setQuery,
  });

  /// The picker's search text, trimmed.
  final String query;

  /// Closes the picker with [option], as though it had been picked from the
  /// list.
  final void Function(SearchableSelectOption<T> option) select;

  /// Replaces the picker's search text.
  final void Function(String text) setQuery;
}

/// Renders something inside the picker itself, above the options, for the
/// current query. Returning null keeps the picker as it was.
///
/// Exists so a selector can offer a richer way to answer than picking a row —
/// without stacking a second dialog on top of this one.
typedef SearchableSelectInlinePanelBuilder<T> =
    Widget? Function(BuildContext context, SearchableSelectInlinePanel<T> panel);

Future<SearchableSelectOption<T>?> showSearchableSelectDialog<T>({
  required BuildContext context,
  required List<SearchableSelectOption<T>> options,
  String? title,
  String searchHintText = 'Search',
  T? selectedValue,
  String emptyText = 'No matching options',
  SearchableSelectCanCreateOption<T>? canCreateOption,
  SearchableSelectCreateOption<T>? onCreateOption,
  SearchableSelectCreateLabelBuilder? createOptionLabelBuilder,
  SearchableSelectCreateOption<T>? onSecondaryCreateOption,
  SearchableSelectCreateLabelBuilder? secondaryCreateOptionLabelBuilder,
  SearchableSelectInlinePanelBuilder<T>? inlinePanelBuilder,
  Rect? anchorRect,
  TextInputType? keyboardType,
  SearchableSelectDeleteOption<T>? onDeleteOption,
  SearchableSelectDeleteBlocked<T>? deleteBlockedReason,
  String initialQuery = '',
  ValueChanged<bool>? onTabOut,
  List<SearchableSelectFilter<T>> filters = const [],
  double? minWidth,
}) {
  if (!context.mounted) return Future.value(null);
  final overlayState = Overlay.maybeOf(context, rootOverlay: true);
  final overlayContext = overlayState?.context ?? context;
  RenderBox? overlayBox;
  RenderBox? anchorBox;
  try {
    overlayBox = overlayContext.mounted ? overlayContext.findRenderObject() as RenderBox? : null;
    anchorBox = context.mounted ? context.findRenderObject() as RenderBox? : null;
  } catch (_) {}
  final isTablet = MediaQuery.of(context).size.width >= 600;
  if (anchorRect == null &&
      overlayBox != null &&
      anchorBox != null &&
      overlayBox.attached &&
      anchorBox.attached &&
      isTablet) {
    try {
      final topLeft = anchorBox.localToGlobal(Offset.zero, ancestor: overlayBox);
      anchorRect = topLeft & anchorBox.size;
    } catch (_) {}
  }

  return showGeneralDialog<SearchableSelectOption<T>>(
    context: context,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierDismissible: true,
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 140),
    pageBuilder: (dialogContext, animation, secondaryAnimation) =>
        _SearchableSelectDialog<T>(
          title: title,
          searchHintText: searchHintText,
          emptyText: emptyText,
          options: options,
          selectedValue: selectedValue,
          anchorRect: anchorRect,
          canCreateOption: canCreateOption,
          onCreateOption: onCreateOption,
          createOptionLabelBuilder: createOptionLabelBuilder,
          onSecondaryCreateOption: onSecondaryCreateOption,
          secondaryCreateOptionLabelBuilder: secondaryCreateOptionLabelBuilder,
          inlinePanelBuilder: inlinePanelBuilder,
          keyboardType: keyboardType,
          onDeleteOption: onDeleteOption,
          deleteBlockedReason: deleteBlockedReason,
          initialQuery: initialQuery,
          onTabOut: onTabOut,
          filters: filters,
          minWidth: minWidth,
        ),
    transitionBuilder: (dialogContext, animation, secondaryAnimation, child) {
      final curvedAnimation = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
      );
      return FadeTransition(
        opacity: curvedAnimation,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.98, end: 1).animate(curvedAnimation),
          child: child,
        ),
      );
    },
  );
}

/// Closes the list a pick was made in — only while that list is still the
/// top route. A second click while it was already closing used to pop the
/// route BENEATH it with the option as its result: the machine dialog's
/// folder (typed Machine?) threw a TypeError half-way through the pop and
/// left the navigator broken, so the next save could not close at all
/// (Sentry PAPER-DESKTOP-3 and -4, 2026-12-01).
void _closeMenu(BuildContext context, [Object? result]) {
  if (!context.mounted) return;
  final route = ModalRoute.of(context);
  if (route == null || !route.isCurrent) return;
  Navigator.of(context).pop(result);
}

/// Whether the search takes the keyboard as the list opens: not on a phone,
/// where it would cover the rows.
bool _takesKeyboard(BuildContext context) => switch (Theme.of(context).platform) {
  TargetPlatform.android || TargetPlatform.iOS => false,
  _ => true,
};

class SearchableSelectField<T> extends FormField<T> {
  SearchableSelectField({
    super.key,
    required this.options,
    required this.onChanged,
    required this.decoration,
    this.tapTargetKey,
    this.value,
    this.fieldEnabled = true,
    this.dialogTitle,
    this.searchHintText = 'Search',
    this.emptyText,
    this.canCreateOption,
    this.onCreateOption,
    this.createOptionLabelBuilder,
    this.onSecondaryCreateOption,
    this.secondaryCreateOptionLabelBuilder,
    this.inlinePanelBuilder,
    this.keyboardType,
    this.onDeleteOption,
    this.deleteBlockedReason,
    this.fieldText,
    this.filters = const [],
    super.validator,
  }) : super(
         initialValue: value,
         builder: (state) {
           final field = state as _SearchableSelectFieldState<T>;
           final widget = field.widget;
           final selected = widget.options
               .where((option) => option.value == state.value)
               .firstOrNull;
           final tapTargetKey = widget.tapTargetKey == widget.key
               ? null
               : widget.tapTargetKey;
           final effectiveDecoration = widget.decoration.copyWith(
             errorText: state.errorText,
             suffixIcon: const Icon(Icons.keyboard_arrow_down_rounded),
           );

           // Tab landing here (the item sheet's keyboard flow) opens the list.
           return Actions(
             actions: {
               OpenDropdownIntent: CallbackAction<OpenDropdownIntent>(
                 onInvoke: (_) {
                   if (!widget.fieldEnabled) return null;
                   field.openSelector();
                   return true;
                 },
               ),
             },
             child: Focus(
             focusNode: field.focusNode,
             canRequestFocus: widget.fieldEnabled,
             onKeyEvent: (node, event) {
               if (!widget.fieldEnabled || event is! KeyDownEvent) {
                 return KeyEventResult.ignored;
               }
               final key = event.logicalKey;
               // Ctrl/Cmd+Enter belongs to whatever holds this field (the
               // item sheet's "save and add another").
               if (HardwareKeyboard.instance.isControlPressed ||
                   HardwareKeyboard.instance.isMetaPressed) {
                 return KeyEventResult.ignored;
               }
               // Enter again, straight after the one that picked: next
               // field, as Tab — not the list again (user, 2026-11-24). Only
               // inside a keyboard flow (the item sheet); elsewhere Enter
               // opens the list as it always did.
               if (EnterTwice.isSecond(event) &&
                   Actions.maybeFind<TabOutIntent>(node.context!) != null) {
                 tabOutFrom(field.focusNode, back: false);
                 return KeyEventResult.handled;
               }
               if (key == LogicalKeyboardKey.enter ||
                   key == LogicalKeyboardKey.numpadEnter ||
                   key == LogicalKeyboardKey.space ||
                   (key == LogicalKeyboardKey.arrowDown &&
                       HardwareKeyboard.instance.isAltPressed)) {
                 field.openSelector();
                 return KeyEventResult.handled;
               }
               // Typing at the closed field starts the search with it.
               final typed = typedCharacter(event);
               if (typed != null) {
                 field.openSelector(initialQuery: typed);
                 return KeyEventResult.handled;
               }
               return KeyEventResult.ignored;
             },
             child: Builder(
               builder: (context) {
                 final focused = Focus.of(context).hasFocus;
                 return InkWell(
                   key: tapTargetKey,
                   canRequestFocus: false,
                   borderRadius:
                       BorderRadius.circular(SoftErpTheme.radiusControl),
                   onTap: widget.fieldEnabled ? field.openSelector : null,
                   child: InputDecorator(
                     decoration: effectiveDecoration.copyWith(
                       // A host that set its own focused border keeps it; the
                       // fallback matches the theme's field radius rather than
                       // drawing a third one (12) beside 14 and 4.
                       focusedBorder: focused
                           ? effectiveDecoration.focusedBorder ??
                               OutlineInputBorder(
                                 borderRadius: BorderRadius.circular(
                                   SoftErpTheme.radiusControl,
                                 ),
                                 borderSide: BorderSide(
                                   color: SoftErpTheme.accent,
                                   width: 1.4,
                                 ),
                               )
                           : effectiveDecoration.focusedBorder,
                     ),
                     isFocused: focused,
                     isEmpty: selected == null,
                     child: selected == null
                         ? const SizedBox.shrink()
                         : Text(
                             widget.fieldText ?? selected.label,
                             maxLines: 1,
                             overflow: TextOverflow.ellipsis,
                             style: TextStyle(
                               fontSize:
                                   MediaQuery.of(context).size.width >= 600
                                   ? 16.0
                                   : 14.0,
                             ),
                           ),
                   ),
                 );
               },
             ),
             ),
           );
         },
       );

  final Key? tapTargetKey;
  final List<SearchableSelectOption<T>> options;
  final ValueChanged<T?> onChanged;
  final InputDecoration decoration;
  final T? value;
  final bool fieldEnabled;
  final String? dialogTitle;
  final String searchHintText;
  final String? emptyText;
  final SearchableSelectCanCreateOption<T>? canCreateOption;
  final SearchableSelectCreateOption<T>? onCreateOption;
  final SearchableSelectCreateLabelBuilder? createOptionLabelBuilder;
  final SearchableSelectCreateOption<T>? onSecondaryCreateOption;
  final SearchableSelectCreateLabelBuilder? secondaryCreateOptionLabelBuilder;
  final SearchableSelectInlinePanelBuilder<T>? inlinePanelBuilder;
  final TextInputType? keyboardType;

  /// A × on each row that takes it out of the list (true when gone). Null:
  /// no ×.
  final SearchableSelectDeleteOption<T>? onDeleteOption;

  /// Why a row's × cannot be used now, drawn disabled with the reason.
  final SearchableSelectDeleteBlocked<T>? deleteBlockedReason;

  /// What the closed field says in place of the picked row's label, where the
  /// host knows more about it than the row does.
  final String? fieldText;

  /// What the open list can be narrowed by, besides its search.
  final List<SearchableSelectFilter<T>> filters;

  @override
  FormFieldState<T> createState() => _SearchableSelectFieldState<T>();
}

class _SearchableSelectFieldState<T> extends FormFieldState<T> {
  final FocusNode focusNode = FocusNode(debugLabel: 'searchable_select_field');

  @override
  SearchableSelectField<T> get widget =>
      super.widget as SearchableSelectField<T>;

  @override
  void dispose() {
    focusNode.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant SearchableSelectField<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value && widget.value != value) {
      setValue(widget.value);
    }
  }

  Future<void> openSelector({String initialQuery = ''}) async {
    bool? tabbedBack;
    final selected = await showSearchableSelectDialog<T>(
      initialQuery: initialQuery,
      context: context,
      options: widget.options,
      title: widget.dialogTitle,
      searchHintText: widget.searchHintText,
      selectedValue: value,
      emptyText: widget.emptyText ?? 'No matching options',
      canCreateOption: widget.canCreateOption,
      onCreateOption: widget.onCreateOption,
      createOptionLabelBuilder: widget.createOptionLabelBuilder,
      onSecondaryCreateOption: widget.onSecondaryCreateOption,
      secondaryCreateOptionLabelBuilder:
          widget.secondaryCreateOptionLabelBuilder,
      inlinePanelBuilder: widget.inlinePanelBuilder,
      keyboardType: widget.keyboardType,
      onDeleteOption: widget.onDeleteOption,
      deleteBlockedReason: widget.deleteBlockedReason,
      onTabOut: (back) => tabbedBack = back,
      filters: widget.filters,
    );
    // Back on the field, picked or not, so Tab goes on from here. A click
    // never focused it, and a keyboard pick left focus wherever the route
    // put it back. Closed by Tab, it then goes on as Tab on the field would.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.fieldEnabled) return;
      focusNode.requestFocus();
      final back = tabbedBack;
      if (back != null) tabOutFrom(focusNode, back: back);
    });
    if (selected == null) {
      return;
    }
    didChange(selected.value);
    widget.onChanged(selected.value);
  }
}

class _SearchableSelectDialog<T> extends StatefulWidget {
  const _SearchableSelectDialog({
    required this.options,
    required this.searchHintText,
    required this.emptyText,
    required this.selectedValue,
    required this.anchorRect,
    required this.canCreateOption,
    required this.onCreateOption,
    required this.createOptionLabelBuilder,
    this.onSecondaryCreateOption,
    this.secondaryCreateOptionLabelBuilder,
    this.inlinePanelBuilder,
    this.title,
    this.keyboardType,
    this.onDeleteOption,
    this.deleteBlockedReason,
    this.initialQuery = '',
    this.onTabOut,
    this.filters = const [],
    this.minWidth,
  });

  final List<SearchableSelectFilter<T>> filters;

  /// How narrow the list may be, where its field is narrower still.
  final double? minWidth;

  /// The search, started with what was typed at the closed field.
  final String initialQuery;

  /// Tab (false) or Shift+Tab (true) in the search: the list closes with
  /// nothing picked and the caller moves on. Null: Tab is not handled here.
  final ValueChanged<bool>? onTabOut;

  final SearchableSelectInlinePanelBuilder<T>? inlinePanelBuilder;
  final List<SearchableSelectOption<T>> options;
  final String? title;
  final String searchHintText;
  final String emptyText;
  final T? selectedValue;
  final Rect? anchorRect;
  final SearchableSelectDeleteOption<T>? onDeleteOption;
  final SearchableSelectDeleteBlocked<T>? deleteBlockedReason;
  final SearchableSelectCanCreateOption<T>? canCreateOption;
  final SearchableSelectCreateOption<T>? onCreateOption;
  final SearchableSelectCreateLabelBuilder? createOptionLabelBuilder;
  final SearchableSelectCreateOption<T>? onSecondaryCreateOption;
  final SearchableSelectCreateLabelBuilder? secondaryCreateOptionLabelBuilder;
  final TextInputType? keyboardType;

  @override
  State<_SearchableSelectDialog<T>> createState() =>
      _SearchableSelectDialogState<T>();
}

class _SearchableSelectDialogState<T>
    extends State<_SearchableSelectDialog<T>> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode(debugLabel: 'searchable_select_search');

  /// Rows deleted while the picker is open: gone from it at once, without
  /// waiting for the caller to hand over a new list.
  final Set<T> _deleted = <T>{};

  static const double _screenPadding = 16;
  static const double _verticalGap = 8;
  static const double _preferredWidth = 300;
  static const double _minHeight = 180;
  static const double _maxHeight = 420;

  /// A field this far down the window opens its list upwards (owner,
  /// 2026-12-15: "below 3/4 of the screen … open it up rather than down";
  /// the one shown was at 73%).
  static const double _upFrom = 0.7;

  /// With filters above its rows, so as many of them still show.
  static const double _maxHeightFiltered = 560;

  /// What each filter that is on is set to, by the filter's name.
  final Map<String, Object> _narrowed = <String, Object>{};

  /// The row Enter takes, moved with ↑ and ↓; null means the best row for
  /// what is typed (see [_SearchableSelectMenu]).
  int? _highlight;

  @override
  void initState() {
    super.initState();
    if (widget.initialQuery.isNotEmpty) {
      _searchController.value = TextEditingValue(
        text: widget.initialQuery,
        selection: TextSelection.collapsed(offset: widget.initialQuery.length),
      );
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  /// A click on a filter takes the keyboard off the search. It goes back, so
  /// ↑ ↓ and Enter work on the rows left; a phone's stays down.
  void _backToSearch() {
    if (mounted && _takesKeyboard(context)) _searchFocus.requestFocus();
  }

  bool _keeps(SearchableSelectOption<T> option) => widget.filters.every((f) {
    final wanted = _narrowed[f.name];
    return wanted == null || f.of(option.value).containsKey(wanted);
  });

  /// The filters' buttons. Each offers what is found among [options], under
  /// the name it has on the first row that has it.
  Widget _filterBar(List<SearchableSelectOption<T>> options) => Padding(
    padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
    child: Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final filter in widget.filters)
          _SearchableSelectFilterButton(
            key: ValueKey<String>('searchable_select_filter_${filter.name}'),
            name: filter.name,
            whyNone: filter.whyNone,
            choices: {
              for (final option in options.reversed)
                ...filter.of(option.value),
            },
            chosen: _narrowed[filter.name],
            onChosen: (choice) {
              if (!mounted) return;
              setState(() {
                _highlight = null;
                if (choice == null) {
                  _narrowed.remove(filter.name);
                } else {
                  _narrowed[filter.name] = choice;
                }
              });
            },
            onClosed: _backToSearch,
          ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final query = _searchController.text.trim().toLowerCase();
    final options = [
      for (final option in widget.options)
        if (!_deleted.contains(option.value)) option,
    ];
    final visibleOptions = options
        .where((option) => option.matchesQuery(query) && _keeps(option))
        .toList(growable: false);
    final onDelete = widget.onDeleteOption;
    return Material(
      color: Colors.transparent,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final layout = _resolveLayout(constraints.biggest);
          final menu = _SearchableSelectMenu<T>(
            title: widget.title,
            searchHintText: widget.searchHintText,
            emptyText: widget.emptyText,
            selectedValue: widget.selectedValue,
            options: visibleOptions,
            allOptions: options,
            // A new search starts from its best row again.
            onQueryChanged: (_) => setState(() => _highlight = null),
            highlight: _highlight,
            // Applied to the highlight as it is now, not as the menu last
            // drew it: two presses inside one frame are two rows.
            onMove: (step, rows, best) => setState(() {
              _highlight = ((_highlight ?? best) + step).clamp(0, rows - 1);
            }),
            searchController: _searchController,
            searchFocus: _searchFocus,
            onTabOut: widget.onTabOut,
            filterBar: widget.filters.isEmpty ? null : _filterBar(options),
            maxHeight: layout.maxHeight,
            canCreateOption: widget.canCreateOption,
            onCreateOption: widget.onCreateOption,
            createOptionLabelBuilder: widget.createOptionLabelBuilder,
            onSecondaryCreateOption: widget.onSecondaryCreateOption,
            inlinePanelBuilder: widget.inlinePanelBuilder,
            secondaryCreateOptionLabelBuilder:
                widget.secondaryCreateOptionLabelBuilder,
            keyboardType: widget.keyboardType,
            onDeleteOption: onDelete == null
                ? null
                : (option) async {
                    final gone = await onDelete(option);
                    if (gone && mounted) {
                      setState(() => _deleted.add(option.value));
                    }
                  },
            deleteBlockedReason: widget.deleteBlockedReason,
          );

          if (layout.centered) {
            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(context).viewInsets.bottom,
              ),
              child: Center(child: menu),
            );
          }

          return Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => Navigator.of(context).maybePop(),
                ),
              ),
              Positioned(
                left: layout.left,
                top: layout.top,
                bottom: layout.bottom,
                width: layout.width,
                child: menu,
              ),
            ],
          );
        },
      ),
    );
  }

  _SearchableSelectLayout _resolveLayout(Size overlaySize) {
    final anchorRect = widget.anchorRect;
    if (anchorRect == null || overlaySize.isEmpty) {
      return const _SearchableSelectLayout.centered();
    }

    final isTablet = overlaySize.width >= 600;
    final preferredWidth =
        widget.minWidth ?? (isTablet ? 400.0 : _preferredWidth);
    final width = math.min(
      overlaySize.width - (_screenPadding * 2),
      math.max(anchorRect.width, preferredWidth),
    );
    final left = anchorRect.left.clamp(
      _screenPadding,
      overlaySize.width - _screenPadding - width,
    );
    final availableBelow =
        overlaySize.height - anchorRect.bottom - _verticalGap - _screenPadding;
    final availableAbove = anchorRect.top - _verticalGap - _screenPadding;
    final low = anchorRect.center.dy >= overlaySize.height * _upFrom;
    final placeBelow =
        availableBelow >= availableAbove ||
        (!low && availableBelow >= _minHeight);
    final maxHeight = math.max(
      _minHeight,
      math.min(
        placeBelow ? availableBelow : availableAbove,
        widget.filters.isEmpty ? _maxHeight : _maxHeightFiltered,
      ),
    );

    if (placeBelow) {
      return _SearchableSelectLayout(
        left: left,
        top: math.min(
          anchorRect.bottom + _verticalGap,
          overlaySize.height - _screenPadding - maxHeight,
        ),
        width: width,
        maxHeight: maxHeight,
      );
    }

    return _SearchableSelectLayout(
      left: left,
      bottom: overlaySize.height - anchorRect.top + _verticalGap,
      width: width,
      maxHeight: maxHeight,
    );
  }
}

class _SearchableSelectMenu<T> extends StatelessWidget {
  const _SearchableSelectMenu({
    this.highlight,
    this.onMove,
    required this.options,
    required this.selectedValue,
    required this.allOptions,
    required this.searchController,
    required this.searchFocus,
    required this.onQueryChanged,
    required this.searchHintText,
    required this.emptyText,
    required this.maxHeight,
    required this.canCreateOption,
    required this.onCreateOption,
    required this.createOptionLabelBuilder,
    this.onSecondaryCreateOption,
    this.secondaryCreateOptionLabelBuilder,
    this.inlinePanelBuilder,
    this.title,
    this.keyboardType,
    this.onDeleteOption,
    this.deleteBlockedReason,
    this.onTabOut,
    this.filterBar,
  });

  /// Drawn between the search and the rows.
  final Widget? filterBar;

  final ValueChanged<bool>? onTabOut;

  /// The row ↑ ↓ moved to, or null for the best row.
  final int? highlight;

  /// ↑ (-1) or ↓ (+1), with how many rows there are and which is best.
  final void Function(int step, int rows, int best)? onMove;

  final SearchableSelectInlinePanelBuilder<T>? inlinePanelBuilder;
  final Future<void> Function(SearchableSelectOption<T> option)? onDeleteOption;
  final SearchableSelectDeleteBlocked<T>? deleteBlockedReason;
  final List<SearchableSelectOption<T>> options;
  final T? selectedValue;
  final List<SearchableSelectOption<T>> allOptions;
  final TextEditingController searchController;
  final FocusNode searchFocus;
  final ValueChanged<String> onQueryChanged;
  final String searchHintText;
  final String emptyText;
  final double maxHeight;
  final String? title;
  final SearchableSelectCanCreateOption<T>? canCreateOption;
  final SearchableSelectCreateOption<T>? onCreateOption;
  final SearchableSelectCreateLabelBuilder? createOptionLabelBuilder;
  final SearchableSelectCreateOption<T>? onSecondaryCreateOption;
  final SearchableSelectCreateLabelBuilder? secondaryCreateOptionLabelBuilder;
  final TextInputType? keyboardType;

  @override
  Widget build(BuildContext context) {
    final query = searchController.text.trim();
    final normalizedQuery = query.toLowerCase();
    final exactMatchExists = allOptions.any(
      (option) => option.normalizedSearchText == normalizedQuery,
    );
    final showCreateOption =
        onCreateOption != null &&
        query.isNotEmpty &&
        !exactMatchExists &&
        (canCreateOption?.call(query, allOptions) ?? true);
    final inlinePanel = inlinePanelBuilder?.call(
      context,
      SearchableSelectInlinePanel<T>(
        query: query,
        select: (option) => _closeMenu(context, option),
        setQuery: (text) {
          searchController.value = TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(offset: text.length),
          );
          // Setting .text does not fire the field's onChanged, so the dialog
          // is told directly or the options would not re-filter.
          onQueryChanged(text);
        },
      ),
    );
    final showSecondaryCreateOption =
        onSecondaryCreateOption != null &&
        query.isNotEmpty &&
        !exactMatchExists &&
        (canCreateOption?.call(query, allOptions) ?? true);
    final createOptionsCount =
        (showCreateOption ? 1 : 0) + (showSecondaryCreateOption ? 1 : 0);
    final rowCount = options.length + createOptionsCount;
    // Before the arrows are touched Enter takes the best row: the exact
    // match, else the first match, else the "add" row when nothing matches.
    // With nothing typed it is the value the field already has — a list
    // opened by Tab must not change it on a bare Enter.
    final exactAt = normalizedQuery.isEmpty && selectedValue != null
        ? options.indexWhere((option) => option.value == selectedValue)
        : options.indexWhere(
            (option) => option.normalizedSearchText == normalizedQuery,
          );
    final bestRow = exactAt >= 0
        ? createOptionsCount + exactAt
        : (options.isNotEmpty ? createOptionsCount : 0);
    final highlighted = rowCount == 0
        ? -1
        : (highlight ?? bestRow).clamp(0, rowCount - 1);

    Future<void> take(int row) async {
      if (row < createOptionsCount) {
        final create = showCreateOption && row == 0
            ? onCreateOption!
            : onSecondaryCreateOption!;
        final created = await create(query);
        if (created != null && context.mounted) _closeMenu(context, created);
        return;
      }
      _closeMenu(context, options[row - createOptionsCount]);
    }

    KeyEventResult onSearchKey(KeyEvent event) {
      if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
        return KeyEventResult.ignored;
      }
      final key = event.logicalKey;
      final tabOut = onTabOut;
      if (key == LogicalKeyboardKey.tab && tabOut != null) {
        // Keep what the field has and go on, as Tab on the closed field does.
        if (event is KeyDownEvent) {
          tabOut(HardwareKeyboard.instance.isShiftPressed);
          _closeMenu(context);
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowDown ||
          key == LogicalKeyboardKey.arrowUp) {
        if (rowCount > 0) {
          onMove?.call(
            key == LogicalKeyboardKey.arrowDown ? 1 : -1,
            rowCount,
            bestRow,
          );
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter) {
        if (event is KeyDownEvent) {
          if (highlighted >= 0) {
            unawaited(take(highlighted));
          } else {
            // Nothing to pick — an empty list (a fresh workspace's Capacity,
            // a Machine Code before its group) with nothing typed. Close it
            // keeping the field as it was, as a pick would, so the next Enter
            // goes on. It used to do nothing, and Enter was stuck in the
            // field (owner, 2026-12-02).
            _closeMenu(context);
          }
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    return FocusTraversalGroup(
      child: Material(
        elevation: 4,
        color: SoftErpTheme.cardSurface,
        shadowColor: const Color(0x14000000),
        surfaceTintColor: SoftErpTheme.cardSurface,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          constraints: BoxConstraints(maxHeight: maxHeight),
          decoration: BoxDecoration(
            color: SoftErpTheme.cardSurface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: SoftErpTheme.adapt(const Color(0xFFE2E8F0))),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (title != null) ...[
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    14,
                    14,
                    14,
                    MediaQuery.of(context).size.width >= 600 ? 14 : 10,
                  ),
                  child: Text(
                    title!,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: SoftErpTheme.adapt(const Color(0xFF2F3744)),
                      fontSize: MediaQuery.of(context).size.width >= 600
                          ? 16.0
                          : 14.0,
                    ),
                  ),
                ),
              ] else
                SizedBox(
                  height: MediaQuery.of(context).size.width >= 600
                      ? 18.0
                      : 14.0,
                ),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  14,
                  0,
                  14,
                  MediaQuery.of(context).size.width >= 600 ? 16 : 12,
                ),
                child: SizedBox(
                  height: MediaQuery.of(context).size.width >= 600
                      ? 48.0
                      : 40.0,
                  child: Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: (_, event) => onSearchKey(event),
                    child: TextField(
                    key: const ValueKey<String>('searchable_select_search'),
                    controller: searchController,
                    focusNode: searchFocus,
                    keyboardType: keyboardType,
                    // An input method's "done" is Enter too.
                    onSubmitted: (_) {
                      if (highlighted >= 0) {
                        unawaited(take(highlighted));
                      } else {
                        _closeMenu(context);
                      }
                    },
                    autofocus: _takesKeyboard(context),
                    textInputAction: TextInputAction.done,
                    onChanged: onQueryChanged,
                    style: TextStyle(
                      fontSize: MediaQuery.of(context).size.width >= 600
                          ? 15.0
                          : 13.0,
                    ),
                    decoration: InputDecoration(
                      hintText: searchHintText,
                      hintStyle: TextStyle(
                        color: SoftErpTheme.adaptInk(const Color(0xFF7B8494)),
                        fontSize: MediaQuery.of(context).size.width >= 600
                            ? 15.0
                            : 13.0,
                        fontWeight: FontWeight.w500,
                      ),
                      prefixIcon: Icon(
                        Icons.search_rounded,
                        size: MediaQuery.of(context).size.width >= 600
                            ? 22.0
                            : 18.0,
                        color: SoftErpTheme.adaptInk(const Color(0xFF7B8494)),
                      ),
                      filled: true,
                      fillColor: SoftErpTheme.adaptFill(const Color(0xFFF7F8FB)),
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: MediaQuery.of(context).size.width >= 600
                            ? 14.0
                            : 10.0,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFE2E8F0))),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: SoftErpTheme.adapt(const Color(0xFFE2E8F0))),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: SoftErpTheme.adapt(const Color(0xFF7C6BFF))),
                      ),
                    ),
                  ),
                  ),
                ),
              ),
              ?filterBar,
              // Flexible has to be a direct child of the Column, so the panel
              // is built above rather than inside a Builder here.
              if (inlinePanel != null)
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    child: inlinePanel,
                  ),
                ),
              Flexible(
                child: options.isEmpty && !showCreateOption
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
                          child: Text(
                            emptyText,
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(color: SoftErpTheme.adapt(const Color(0xFF6B7280))),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      )
                    : ListView.separated(
                        shrinkWrap: true,
                        padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                        itemCount: options.length + createOptionsCount,
                        separatorBuilder: (context, index) =>
                            const SizedBox(height: 2),
                        itemBuilder: (context, index) {
                          var currentCreateCount = 0;
                          if (showCreateOption && index == currentCreateCount) {
                            return _SearchableSelectCreateTile<T>(
                              highlighted: index == highlighted,
                              query: query,
                              label:
                                  createOptionLabelBuilder?.call(query) ??
                                  'Create "$query"',
                              onCreateOption: onCreateOption!,
                              icon: Icons.add_circle_outline_rounded,
                            );
                          }
                          if (showCreateOption) currentCreateCount++;

                          if (showSecondaryCreateOption &&
                              index == currentCreateCount) {
                            return _SearchableSelectCreateTile<T>(
                              highlighted: index == highlighted,
                              query: query,
                              label:
                                  secondaryCreateOptionLabelBuilder?.call(
                                    query,
                                  ) ??
                                  'Create secondary "$query"',
                              onCreateOption: onSecondaryCreateOption!,
                              icon: Icons.add_task_rounded,
                            );
                          }
                          if (showSecondaryCreateOption) currentCreateCount++;

                          final optionIndex = index - createOptionsCount;
                          final option = options[optionIndex];
                          final tile = _SearchableSelectOptionTile<T>(
                            highlighted: index == highlighted,
                            option: option,
                            isSelected: option.value == selectedValue,
                            onDelete: onDeleteOption == null
                                ? null
                                : () => onDeleteOption!(option),
                            deleteBlockedReason: deleteBlockedReason?.call(
                              option,
                            ),
                          );
                          final section = option.section;
                          if (section == null ||
                              (optionIndex > 0 &&
                                  options[optionIndex - 1].section ==
                                      section)) {
                            return tile;
                          }
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Padding(
                                padding: EdgeInsets.fromLTRB(
                                  8,
                                  optionIndex == 0 ? 0 : 10,
                                  8,
                                  4,
                                ),
                                child: Text(
                                  section,
                                  style: TextStyle(
                                    color: SoftErpTheme.textSecondary,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              tile,
                            ],
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One filter of the list: its name, or what it is set to with a × to take it
/// off. It opens a list of its own, the same as any other.
class _SearchableSelectFilterButton extends StatelessWidget {
  const _SearchableSelectFilterButton({
    super.key,
    required this.name,
    required this.whyNone,
    required this.choices,
    required this.chosen,
    required this.onChosen,
    required this.onClosed,
  });

  final String name;
  final String whyNone;
  final Map<Object, String> choices;
  final Object? chosen;

  /// Null takes the filter off.
  final ValueChanged<Object?> onChosen;

  /// Its list has closed, or the filter was taken off.
  final VoidCallback onClosed;

  Future<void> _choose(BuildContext context) async {
    final sorted = choices.entries.toList()
      ..sort((a, b) => a.value.toLowerCase().compareTo(b.value.toLowerCase()));
    final picked = await showSearchableSelectDialog<Object>(
      context: context,
      title: name,
      searchHintText: 'Search ${name.toLowerCase()}',
      selectedValue: chosen,
      // Inside the list it narrows.
      minWidth: 280,
      options: [
        for (final one in sorted)
          SearchableSelectOption<Object>(value: one.key, label: one.value),
      ],
    );
    if (picked != null) onChosen(picked.value);
    onClosed();
  }

  @override
  Widget build(BuildContext context) {
    final on = chosen != null;
    final ink = on ? SoftErpTheme.accentInk : SoftErpTheme.textPrimary;
    final shape = BorderRadius.circular(999);
    return Tooltip(
      message: choices.isEmpty
          ? whyNone
          : on
          ? '$name: ${choices[chosen]}'
          : 'Choose a ${name.toLowerCase()}',
      child: Opacity(
        opacity: choices.isEmpty ? 0.5 : 1,
        child: Material(
          color: on ? SoftErpTheme.accentSurface : SoftErpTheme.cardSurfaceAlt,
          shape: RoundedRectangleBorder(
            borderRadius: shape,
            side: BorderSide(
              color: on ? SoftErpTheme.accent : SoftErpTheme.border,
            ),
          ),
          child: InkWell(
            // The search keeps the keyboard.
            canRequestFocus: false,
            borderRadius: shape,
            onTap: choices.isEmpty ? null : () => _choose(context),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 8, 0),
              child: SizedBox(
                height: 34,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        on ? choices[chosen] ?? name : name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: ink,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    if (on)
                      InkWell(
                        key: ValueKey<String>(
                          'searchable_select_filter_off_$name',
                        ),
                        canRequestFocus: false,
                        customBorder: const CircleBorder(),
                        onTap: () {
                          onChosen(null);
                          onClosed();
                        },
                        child: Tooltip(
                          message: 'Any ${name.toLowerCase()}',
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Icon(Icons.close_rounded, size: 18, color: ink),
                          ),
                        ),
                      )
                    else
                      Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 20,
                        color: ink,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SearchableSelectOptionTile<T> extends StatefulWidget {
  const _SearchableSelectOptionTile({
    this.highlighted = false,
    required this.option,
    required this.isSelected,
    this.onDelete,
    this.deleteBlockedReason,
  });

  final SearchableSelectOption<T> option;
  final bool isSelected;

  /// The row Enter in the search box would take.
  final bool highlighted;

  /// Null draws no delete button.
  final Future<void> Function()? onDelete;

  /// Draws the delete button disabled, with this as the reason.
  final String? deleteBlockedReason;

  @override
  State<_SearchableSelectOptionTile<T>> createState() =>
      _SearchableSelectOptionTileState<T>();
}

class _SearchableSelectOptionTileState<T>
    extends State<_SearchableSelectOptionTile<T>> {
  bool _isFocused = false;
  bool _isHovered = false;

  @override
  void didUpdateWidget(covariant _SearchableSelectOptionTile<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Kept in view as ↑ ↓ move up and down a long list.
    if (widget.highlighted && !oldWidget.highlighted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          Scrollable.ensureVisible(
            context,
            alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
            alignment: 0.5,
          );
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final baseColor = widget.option.highlightColor;
    final active = _isFocused || _isHovered || widget.highlighted;
    final backgroundColor = active
        ? (baseColor != null
              ? baseColor.withValues(alpha: 0.25)
              : SoftErpTheme.adaptFill(const Color(0xFFEDE9FF)))
        : widget.isSelected
        ? SoftErpTheme.adaptFill(const Color(0xFFF3F0FF))
        : (baseColor != null
              ? baseColor.withValues(alpha: 0.08)
              : SoftErpTheme.cardSurface);

    void selectOption() {
      _closeMenu(context, widget.option);
    }

    return FocusableActionDetector(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
      },
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (intent) {
            selectOption();
            return null;
          },
        ),
      },
      onShowFocusHighlight: (focused) {
        setState(() {
          _isFocused = focused;
        });
      },
      onShowHoverHighlight: (hovered) {
        setState(() {
          _isHovered = hovered;
        });
      },
      child: Material(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          canRequestFocus: false,
          borderRadius: BorderRadius.circular(10),
          onTap: selectOption,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: MediaQuery.of(context).size.width >= 600
                  ? 16.0
                  : 12.0,
              vertical: MediaQuery.of(context).size.width >= 600 ? 14.0 : 11.0,
            ),
            child: Row(
              children: [
                if (baseColor != null) ...[
                  Container(
                    width: MediaQuery.of(context).size.width >= 600
                        ? 10.0
                        : 8.0,
                    height: MediaQuery.of(context).size.width >= 600
                        ? 10.0
                        : 8.0,
                    decoration: BoxDecoration(
                      color: baseColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  SizedBox(
                    width: MediaQuery.of(context).size.width >= 600
                        ? 10.0
                        : 8.0,
                  ),
                ],
                Expanded(
                  child: Tooltip(
                    message: widget.option.detail == null
                        ? widget.option.label
                        : [
                            widget.option.label,
                            widget.option.subtitle ?? '',
                            widget.option.detail!,
                          ].where((line) => line.isNotEmpty).join('\n'),
                    waitDuration: const Duration(milliseconds: 400),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          widget.option.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: SoftErpTheme.adaptInk(const Color(0xFF2F3744)),
                            fontSize: MediaQuery.of(context).size.width >= 600
                                ? 15.0
                                : 13.0,
                            fontWeight: widget.isSelected
                                ? FontWeight.w700
                                : FontWeight.w500,
                          ),
                        ),
                        for (final line in [
                          widget.option.subtitle ?? '',
                          widget.option.detail ?? '',
                        ].where((line) => line.trim().isNotEmpty))
                          Text(
                            line,
                            maxLines: widget.option.detail == null ? 1 : 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: SoftErpTheme.adaptInk(const Color(0xFF7B8494)),
                              fontSize:
                                  MediaQuery.of(context).size.width >= 600
                                  ? 13.0
                                  : 12.0,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                SizedBox(
                  width: MediaQuery.of(context).size.width >= 600 ? 12.0 : 10.0,
                ),
                AnimatedOpacity(
                  opacity: widget.isSelected ? 1 : 0,
                  duration: const Duration(milliseconds: 120),
                  child: Icon(
                    Icons.check_rounded,
                    size: MediaQuery.of(context).size.width >= 600
                        ? 22.0
                        : 18.0,
                    color: SoftErpTheme.adaptInk(const Color(0xFF6C63FF)),
                  ),
                ),
                if (widget.onDelete != null)
                  // Drawn disabled, with the reason, rather than hidden.
                  IconButton(
                    key: ValueKey<String>(
                      'searchable_select_delete_${widget.option.label}',
                    ),
                    tooltip:
                        widget.deleteBlockedReason ??
                        'Remove “${widget.option.label}” from the list',
                    visualDensity: VisualDensity.compact,
                    color: SoftErpTheme.adaptInk(const Color(0xFFB91C1C)),
                    // An ×: "take this out of the list" (owner, 2026-12-02).
                    icon: const Icon(Icons.close_rounded, size: 20),
                    onPressed: widget.deleteBlockedReason != null
                        ? null
                        : widget.onDelete,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SearchableSelectCreateTile<T> extends StatefulWidget {
  const _SearchableSelectCreateTile({
    this.highlighted = false,
    required this.query,
    required this.label,
    required this.onCreateOption,
    this.icon = Icons.add_circle_outline_rounded,
  });

  final String query;
  final String label;
  final SearchableSelectCreateOption<T> onCreateOption;
  final IconData icon;

  /// The row Enter in the search box would take.
  final bool highlighted;

  @override
  State<_SearchableSelectCreateTile<T>> createState() =>
      _SearchableSelectCreateTileState<T>();
}

class _SearchableSelectCreateTileState<T>
    extends State<_SearchableSelectCreateTile<T>> {
  bool _isCreating = false;
  bool _isFocused = false;

  @override
  void didUpdateWidget(covariant _SearchableSelectCreateTile<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Kept in view as ↑ ↓ move up and down a long list.
    if (widget.highlighted && !oldWidget.highlighted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          Scrollable.ensureVisible(
            context,
            alignmentPolicy: ScrollPositionAlignmentPolicy.explicit,
            alignment: 0.5,
          );
        }
      });
    }
  }

  Future<void> _create() async {
    if (_isCreating) {
      return;
    }
    setState(() {
      _isCreating = true;
    });
    try {
      final created = await widget.onCreateOption(widget.query);
      if (!mounted || created == null) {
        return;
      }
      _closeMenu(context, created);
    } finally {
      if (mounted) {
        setState(() {
          _isCreating = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final backgroundColor = _isFocused || widget.highlighted
        ? SoftErpTheme.adaptFill(const Color(0xFFEDE9FF))
        : SoftErpTheme.adaptFill(const Color(0xFFF8FAFF));

    return FocusableActionDetector(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
      },
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (intent) {
            _create();
            return null;
          },
        ),
      },
      onShowFocusHighlight: (focused) {
        setState(() {
          _isFocused = focused;
        });
      },
      child: Material(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: _isCreating ? null : _create,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: MediaQuery.of(context).size.width >= 600
                  ? 16.0
                  : 12.0,
              vertical: MediaQuery.of(context).size.width >= 600 ? 14.0 : 11.0,
            ),
            child: Row(
              children: [
                _isCreating
                    ? SizedBox(
                        width: MediaQuery.of(context).size.width >= 600
                            ? 22.0
                            : 18.0,
                        height: MediaQuery.of(context).size.width >= 600
                            ? 22.0
                            : 18.0,
                        child: const CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        widget.icon,
                        size: MediaQuery.of(context).size.width >= 600
                            ? 22.0
                            : 18.0,
                        color: SoftErpTheme.adaptInk(const Color(0xFF7C6BFF)),
                      ),
                SizedBox(
                  width: MediaQuery.of(context).size.width >= 600 ? 12.0 : 10.0,
                ),
                Expanded(
                  child: Text(
                    widget.label,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: SoftErpTheme.accentInk,
                      fontWeight: FontWeight.w600,
                      fontSize: MediaQuery.of(context).size.width >= 600
                          ? 15.0
                          : 13.0,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SearchableSelectLayout {
  const _SearchableSelectLayout({
    required this.left,
    required this.width,
    required this.maxHeight,
    this.top,
    this.bottom,
  }) : centered = false;

  const _SearchableSelectLayout.centered()
    : left = 0,
      width = 320,
      maxHeight = 420,
      top = null,
      bottom = null,
      centered = true;

  final double left;
  final double width;
  final double maxHeight;
  final double? top;
  final double? bottom;
  final bool centered;
}

extension<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}

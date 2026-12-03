import 'package:flutter/material.dart';

import 'app_popups.dart';
import 'translation_languages.dart';

class TranslationDirectionPreference extends StatelessWidget {
  const TranslationDirectionPreference({
    super.key,
    this.triggerKey,
    required this.value,
    required this.onChanged,
    this.stacked = false,
  });

  final Key? triggerKey;
  final TranslationDirection value;
  final ValueChanged<TranslationDirection>? onChanged;
  final bool stacked;

  Future<void> _open(BuildContext context) async {
    final selection = await showAuralisDialog<TranslationDirection>(
      context: context,
      builder: (_) => _TranslationDirectionDialog(value),
    );
    if (context.mounted && selection != null && selection != value) {
      onChanged?.call(selection);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final label = Text(
      'Direction',
      style: TextStyle(
        fontSize: stacked ? 12 : 13,
        color: stacked ? colors.onSurfaceVariant : colors.onSurface,
      ),
    );
    final button = Container(
      constraints: const BoxConstraints(minHeight: 48),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: colors.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              value.label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
            ),
          ),
          const SizedBox(width: 8),
          Icon(Icons.expand_more_rounded, size: 18, color: colors.primary),
        ],
      ),
    );
    return Padding(
      padding: EdgeInsets.only(top: stacked ? 0 : 6, bottom: stacked ? 10 : 6),
      child: Semantics(
        button: true,
        enabled: onChanged != null,
        child: InkWell(
          key: triggerKey,
          borderRadius: BorderRadius.circular(14),
          onTap: onChanged == null ? null : () => _open(context),
          child: stacked
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                      child: label,
                    ),
                    button,
                  ],
                )
              : Row(
                  children: [
                    Expanded(flex: 2, child: label),
                    const SizedBox(width: 12),
                    Expanded(flex: 3, child: button),
                  ],
                ),
        ),
      ),
    );
  }
}

class _TranslationDirectionDialog extends StatefulWidget {
  const _TranslationDirectionDialog(this.initial);

  final TranslationDirection initial;

  @override
  State<_TranslationDirectionDialog> createState() =>
      _TranslationDirectionDialogState();
}

class _TranslationDirectionDialogState
    extends State<_TranslationDirectionDialog> {
  late var _from = widget.initial.from;
  late var _to = widget.initial.to;
  var _choosingSource = false;
  final _controlsKey = GlobalKey();
  final _search = TextEditingController();
  final _results = ScrollController();

  @override
  void dispose() {
    _search.dispose();
    _results.dispose();
    super.dispose();
  }

  void _resetScroll() {
    if (_results.hasClients) _results.jumpTo(0);
  }

  void _switchSide(bool source) {
    if (_choosingSource == source) return;
    _search.clear();
    _resetScroll();
    setState(() => _choosingSource = source);
  }

  void _select(TranslationLanguage language) {
    FocusScope.of(context).unfocus();
    setState(() {
      if (_choosingSource) {
        _from = language;
      } else {
        _to = language;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final choice = TranslationDirection.between(_from, _to);
    final query = _search.text.trim().toLowerCase();
    final options = [
      for (final language in TranslationLanguage.values)
        if ((_choosingSource ||
                language != TranslationLanguage.automatic &&
                    language != TranslationLanguage.english) &&
            (language.label.toLowerCase().contains(query) ||
                language.code == query ||
                language == TranslationLanguage.automatic &&
                    'auto detect'.contains(query)))
          language,
    ];
    final exactCode = options.indexWhere((language) => language.code == query);
    if (exactCode > 0) options.insert(0, options.removeAt(exactCode));
    final current = _choosingSource ? _from : _to;
    final controls = Column(
      key: _controlsKey,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: AuralisChoiceTile(
                key: const ValueKey('translation-source'),
                title: const Text('From'),
                subtitle: Text(
                  _from.label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                selected: _choosingSource,
                onTap: () => _switchSide(true),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: AuralisChoiceTile(
                key: const ValueKey('translation-target'),
                title: const Text('To'),
                subtitle: Text(
                  _to.label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                selected: !_choosingSource,
                onTap: () => _switchSide(false),
              ),
            ),
          ],
        ),
        if (choice == null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(
              'Choose two different languages.',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        const SizedBox(height: 6),
        TextField(
          key: const ValueKey('translation-language-search'),
          controller: _search,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: 'Search languages',
            prefixIcon: const Icon(Icons.search_rounded, size: 20),
            isDense: true,
            suffixIcon: query.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear search',
                    onPressed: () {
                      _search.clear();
                      _resetScroll();
                      setState(() {});
                    },
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
          ),
          onChanged: (_) {
            _resetScroll();
            setState(() {});
          },
          onSubmitted: (_) {
            if (options.length == 1) _select(options.single);
          },
        ),
        const SizedBox(height: 6),
      ],
    );
    return AuralisDialog(
      title: const AuralisDialogTitle(
        'Translation direction',
        leading: AuralisDialogIcon(Icons.translate_rounded),
      ),
      width: 620,
      maxHeight: 600,
      scrollable: false,
      content: LayoutBuilder(
        builder: (context, size) {
          final largeText = MediaQuery.textScalerOf(context).scale(14) > 17.5;
          final compact = size.maxHeight < (largeText ? 340 : 265);
          final columns = size.maxWidth >= 430 && !largeText;
          final children = SliverChildBuilderDelegate((context, index) {
            final language = options[index];
            return AuralisChoiceTile(
              key: ValueKey('translation-language-${language.code}'),
              title: Text(language.label),
              selected: language == current,
              onTap: () => _select(language),
            );
          }, childCount: options.length);
          final list = CustomScrollView(
            controller: _results,
            primary: false,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              if (compact) SliverToBoxAdapter(child: controls),
              if (options.isEmpty)
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text('No languages found'),
                  ),
                )
              else if (columns)
                SliverGrid(
                  delegate: children,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    crossAxisSpacing: 8,
                    mainAxisExtent: 52,
                  ),
                )
              else
                SliverList(delegate: children),
            ],
          );
          if (compact) return list;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              controls,
              Expanded(child: list),
            ],
          );
        },
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: choice == null
              ? null
              : () => Navigator.pop(context, choice),
          child: const Text('Apply'),
        ),
      ],
    );
  }
}

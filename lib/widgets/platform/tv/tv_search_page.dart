import 'package:baka/source/models/source_search_result.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:baka/pages/search/open_search_series.dart';
import 'package:baka/pages/search/search_controller.dart';
import 'package:baka/pages/search/search_verification_page.dart';
import 'package:baka/app/app_scope.dart';
import 'package:baka/instance.dart';
import 'package:baka/services/search/search_history_store.dart';
import 'package:baka/app/navigation.dart';
import 'package:baka/playback/domain/playback_request.dart';
import 'package:baka/widgets/platform/tv/tv_focusable.dart';
import 'package:baka/widgets/common/value_selector.dart';
import 'package:baka/widgets/platform/tv/tv_theme_util.dart';
import 'package:baka/widgets/anime/post_card.dart';

class TvSearchPage extends StatefulWidget {
  final String? initialKeyword;
  final int? initialSource;
  const TvSearchPage({this.initialKeyword, this.initialSource, super.key});

  @override
  State<TvSearchPage> createState() => _TvSearchPageState();
}

class _TvSearchPageState extends State<TvSearchPage>
    with WidgetsBindingObserver {
  static const List<String> _keypadKeys = [
    'A',
    'B',
    'C',
    'D',
    'E',
    'F',
    'G',
    'H',
    'I',
    'J',
    'K',
    'L',
    'M',
    'N',
    'O',
    'P',
    'Q',
    'R',
    'S',
    'T',
    'U',
    'V',
    'W',
    'X',
    'Y',
    'Z',
    '0',
    '1',
    '2',
    '3',
    '4',
    '5',
    '6',
    '7',
    '8',
    '9',
  ];

  late final _svc = AnimeSearchController(
    repository: AppScope.of(context).sources,
    historyStore: SearchHistoryStore(Instances.sp),
    initialKeyword: widget.initialKeyword,
    initialSource: widget.initialSource,
  );
  final _searchBoxFocusNode = FocusNode();
  final _firstKeyFocusNode = FocusNode();
  late final _textFieldFocusNode = FocusNode(
    skipTraversal: true,
    canRequestFocus: false,
    onKeyEvent: _handleTextFieldKeyEvent,
  );
  bool _showKeypad = false;
  bool _editingInline = false;
  double _lastBottomInset = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _textFieldFocusNode.addListener(_onTextFieldFocusChanged);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _textFieldFocusNode.removeListener(_onTextFieldFocusChanged);
    _searchBoxFocusNode.dispose();
    _firstKeyFocusNode.dispose();
    _textFieldFocusNode.dispose();
    _svc.dispose();
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    if (!mounted) return;
    final view = View.maybeOf(context);
    if (view == null) return;
    final bottomInset = view.viewInsets.bottom;
    final keyboardClosed = _lastBottomInset > 0 && bottomInset == 0;
    _lastBottomInset = bottomInset;
    if (keyboardClosed && _editingInline) {
      _exitInlineEditing();
    }
  }

  void _onTextFieldFocusChanged() {
    final editing = _textFieldFocusNode.hasFocus;
    if (!editing && _textFieldFocusNode.canRequestFocus) {
      _textFieldFocusNode.canRequestFocus = false;
      SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
    }
    if (_editingInline != editing && mounted) {
      setState(() => _editingInline = editing);
    }
  }

  void _exitInlineEditing({TraversalDirection? moveFocus}) {
    _textFieldFocusNode.canRequestFocus = false;
    SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
    _searchBoxFocusNode.requestFocus();
    if (moveFocus != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _searchBoxFocusNode.hasFocus) {
          _searchBoxFocusNode.focusInDirection(moveFocus);
        }
      });
    }
  }

  KeyEventResult _handleTextFieldKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.goBack) {
      _exitInlineEditing();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _exitInlineEditing(moveFocus: TraversalDirection.down);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _exitInlineEditing(moveFocus: TraversalDirection.up);
      return KeyEventResult.handled;
    }
    final text = _svc.input.text;
    final selection = _svc.input.selection;
    if (key == LogicalKeyboardKey.arrowLeft &&
        (text.isEmpty ||
            (selection.isCollapsed && selection.baseOffset <= 0))) {
      _exitInlineEditing(moveFocus: TraversalDirection.left);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight &&
        (text.isEmpty ||
            (selection.isCollapsed && selection.baseOffset >= text.length))) {
      _exitInlineEditing(moveFocus: TraversalDirection.right);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _openKeypad() {
    if (_editingInline) {
      _exitInlineEditing();
    }
    if (!_showKeypad) {
      setState(() => _showKeypad = true);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _showKeypad) _firstKeyFocusNode.requestFocus();
    });
  }

  void _closeKeypad({bool restoreSearchFocus = true}) {
    if (_showKeypad) {
      setState(() => _showKeypad = false);
    }
    if (restoreSearchFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchBoxFocusNode.requestFocus();
      });
    }
  }

  void _openSystemIme() {
    if (_showKeypad) {
      setState(() => _showKeypad = false);
    }
    _textFieldFocusNode.canRequestFocus = true;
    _textFieldFocusNode.requestFocus();
  }

  void _appendCharacter(String ch) {
    final text = _svc.input.text + ch;
    _svc.input.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _backspace() {
    final text = _svc.input.text;
    if (text.isEmpty) return;
    final updated = text.characters.skipLast(1).toString();
    _svc.input.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: updated.length),
    );
  }

  void _submitFromKeypad() {
    _closeKeypad();
    _svc.submit();
  }

  @override
  Widget build(BuildContext context) {
    final trappingBack = _editingInline || _showKeypad;
    return PopScope(
      canPop: !trappingBack,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_editingInline) {
          _exitInlineEditing();
        } else if (_showKeypad) {
          _closeKeypad();
        }
      },
      child: CallbackShortcuts(
        bindings: {
          if (_showKeypad) ...{
            const SingleActivator(LogicalKeyboardKey.escape): _closeKeypad,
            const SingleActivator(LogicalKeyboardKey.goBack): _closeKeypad,
          },
        },
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                flex: 4,
                child: Container(
                  decoration: BoxDecoration(
                    color: context.tvHighlightColor(0.04),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(
                      color: context.tvHighlightColor(0.08),
                      width: 1,
                    ),
                  ),
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '搜索中心',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: context.tvTextColor,
                        ),
                      ),
                      const SizedBox(height: 14),

                      Row(
                        children: [
                          Expanded(
                            child: TvFocusable(
                              focusNode: _searchBoxFocusNode,
                              autofocus: true,
                              onPressed: _openKeypad,
                              borderRadius: BorderRadius.circular(16),
                              focusScale: 1,
                              enableGlow: false,
                              child: Container(
                                height: 48,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                ),
                                decoration: BoxDecoration(
                                  color: context.tvHighlightColor(0.06),
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                    color: context.tvHighlightColor(0.1),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.search,
                                      color: context.tvTextSecondaryColor,
                                      size: 20,
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: TextField(
                                        controller: _svc.input,
                                        focusNode: _textFieldFocusNode,
                                        readOnly: !_editingInline,
                                        showCursor: _editingInline,
                                        style: TextStyle(
                                          color: context.tvTextColor,
                                          fontSize: 15,
                                        ),
                                        decoration: InputDecoration(
                                          hintText: '按确认键输入关键词...',
                                          hintStyle: TextStyle(
                                            color: context.tvTextHintColor,
                                            fontSize: 15,
                                          ),
                                          border: InputBorder.none,
                                          isDense: true,
                                          contentPadding: EdgeInsets.zero,
                                        ),
                                        onTap: _editingInline
                                            ? null
                                            : _openKeypad,
                                        onEditingComplete: _exitInlineEditing,
                                        onSubmitted: (_) {
                                          _exitInlineEditing();
                                          _svc.submit();
                                        },
                                        textInputAction: TextInputAction.search,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          ValueSelector<TextEditingValue, bool>(
                            valueListenable: _svc.input,
                            select: (value) => value.text.isNotEmpty,
                            builder: (_, hasText) {
                              if (!hasText) {
                                return const SizedBox.shrink();
                              }
                              return Padding(
                                padding: const EdgeInsets.only(left: 8),
                                child: TvFocusable(
                                  onPressed: () {
                                    _searchBoxFocusNode.requestFocus();
                                    _svc.submit('');
                                  },
                                  borderRadius: BorderRadius.circular(14),
                                  focusScale: 1,
                                  enableGlow: false,
                                  child: Container(
                                    width: 44,
                                    height: 48,
                                    decoration: BoxDecoration(
                                      color: context.tvHighlightColor(0.06),
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(
                                        color: context.tvHighlightColor(0.1),
                                      ),
                                    ),
                                    child: Icon(
                                      Icons.close,
                                      color: context.tvTextSecondaryColor,
                                      size: 18,
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ],
                      ),

                      const SizedBox(height: 14),
                      if (_showKeypad)
                        Expanded(child: _buildKeypad())
                      else ...[
                        Text(
                          '搜索源选择',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                            color: context.tvTextSecondaryColor,
                          ),
                        ),
                        const SizedBox(height: 10),
                        _buildSourceChips(),

                        const SizedBox(height: 18),
                        Expanded(child: _buildRecentHistoryView()),
                      ],
                    ],
                  ),
                ),
              ),

              const SizedBox(width: 24),

              Expanded(flex: 6, child: _buildResultsArea()),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildKeypad() {
    final primary = Theme.of(context).colorScheme.primary;
    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (_, constraints) {
              const rows = 6;
              const spacing = 4.0;
              final keyHeight =
                  ((constraints.maxHeight - spacing * (rows - 1)) / rows).clamp(
                    24.0,
                    48.0,
                  );
              return GridView.builder(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 6,
                  mainAxisSpacing: spacing,
                  crossAxisSpacing: spacing,
                  mainAxisExtent: keyHeight,
                ),
                itemCount: _keypadKeys.length,
                itemBuilder: (_, index) {
                  final label = _keypadKeys[index];
                  return TvFocusable(
                    focusNode: index == 0 ? _firstKeyFocusNode : null,
                    onPressed: () => _appendCharacter(label.toLowerCase()),
                    borderRadius: BorderRadius.circular(8),
                    focusScale: 1.06,
                    focusBorderWidth: 2,
                    enableGlow: false,
                    child: Container(
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: context.tvHighlightColor(0.07),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        label,
                        style: TextStyle(
                          color: context.tvTextColor,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _buildKeypadAction(
                label: '空格',
                onPressed: () => _appendCharacter(' '),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: _buildKeypadAction(label: '退格', onPressed: _backspace),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: _buildKeypadAction(
                label: '清空',
                onPressed: () => _svc.input.clear(),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: _buildKeypadAction(
                label: '系统键盘',
                onPressed: _openSystemIme,
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: _buildKeypadAction(
                label: '搜索',
                backgroundColor: primary,
                textColor: Colors.white,
                onPressed: _submitFromKeypad,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildKeypadAction({
    required String label,
    required VoidCallback onPressed,
    Color? backgroundColor,
    Color? textColor,
  }) {
    return TvFocusable(
      onPressed: onPressed,
      borderRadius: BorderRadius.circular(10),
      focusScale: 1.04,
      focusBorderWidth: 2,
      enableGlow: false,
      child: Container(
        height: 34,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: backgroundColor ?? context.tvHighlightColor(0.09),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: textColor ?? context.tvTextColor,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  Widget _buildSourceChips() => SizedBox(
    height: MediaQuery.textScalerOf(context).scale(13) * 1.5 + 28,
    child: ValueListenableBuilder(
      valueListenable: _svc.sources,
      builder: (_, sources, _) => ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: sources.items.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (_, index) => TvFocusableChip(
          label: sources.items[index].label,
          isSelected: index == sources.selected,
          fontSize: 13,
          onPressed: () => _svc.selectSource(index),
        ),
      ),
    ),
  );

  Widget _buildRecentHistoryView() {
    return ValueListenableBuilder<List<String>>(
      valueListenable: _svc.history,
      builder: (_, history, _) {
        if (history.isEmpty) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  '最近搜索',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: context.tvTextSecondaryColor,
                  ),
                ),
                const Spacer(),
                TvFocusable(
                  onPressed: () {
                    _searchBoxFocusNode.requestFocus();
                    _svc.clearHistory();
                  },
                  borderRadius: BorderRadius.circular(12),
                  focusScale: 1,
                  enableGlow: false,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    child: Text(
                      '清除',
                      style: TextStyle(color: Colors.redAccent, fontSize: 12),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Expanded(
              child: SingleChildScrollView(
                physics: const BouncingScrollPhysics(),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final item in history)
                      TvFocusableChip(
                        key: ValueKey(item),
                        label: item,
                        fontSize: 13,
                        onPressed: () => _svc.submit(item),
                      ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  void _openResult(BuildContext context, SourceSearchResult item) {
    if (item.series != null) {
      openSearchSeries(context, item, _svc.repository);
    } else if (item.source == 'bgm') {
      NavigationService.toPlayback(
        context,
        PlaybackRequest.fromMap(item.cardData),
      );
    } else {
      NavigationService.toDetail(context, item.cardData);
    }
  }

  Widget _buildResultsArea() => ValueListenableBuilder(
    valueListenable: _svc.results,
    builder: (context, results, _) {
      if (results.isEmpty) {
        return ValueListenableBuilder(
          valueListenable: _svc.status,
          builder: (_, status, _) => switch (status) {
            SearchStatus.history => _message(
              Icons.search_rounded,
              '搜索你想看的番剧',
              '左侧选择好搜索源，输入剧名或角色',
            ),
            SearchStatus.loading => const Center(child: Text('正在搜索…')),
            SearchStatus.failed => Center(
              child: TvFocusableChip(
                label: _svc.verificationPage != null
                    ? '站点要求验证，打开搜索页'
                    : '搜索失败，点击重试',
                onPressed: _svc.verificationPage != null
                    ? () => verifySearch(context, _svc)
                    : _svc.submit,
              ),
            ),
            SearchStatus.done => _message(
              Icons.search_off_rounded,
              '未找到相关结果',
              '请尝试更换搜索词或选择其他源',
            ),
          },
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ValueListenableBuilder(
            valueListenable: _svc.status,
            builder: (_, status, _) => Text(
              status == SearchStatus.loading
                  ? '已找到 ${results.length} 项，正在搜索其他源…'
                  : '搜索结果 (${results.length})',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: context.tvTextColor,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Expanded(
            child: GridView.builder(
              physics: const BouncingScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 4,
                childAspectRatio: 0.55,
                crossAxisSpacing: 16,
                mainAxisSpacing: 24,
              ),
              itemCount: results.length,
              itemBuilder: (_, index) =>
                  _TvSearchResultCard(results[index], onOpen: _openResult),
            ),
          ),
        ],
      );
    },
  );

  Widget _message(IconData icon, String title, String hint) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, color: context.tvTextHintColor, size: 64),
        const SizedBox(height: 16),
        Text(
          title,
          style: TextStyle(
            color: context.tvTextColor,
            fontSize: 18,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          hint,
          style: TextStyle(color: context.tvTextHintColor, fontSize: 13),
        ),
      ],
    ),
  );
}

class _TvSearchResultCard extends StatelessWidget {
  const _TvSearchResultCard(this.item, {required this.onOpen});
  final SourceSearchResult item;
  final void Function(BuildContext, SourceSearchResult) onOpen;

  @override
  Widget build(BuildContext context) {
    final score = item.source == 'bgm'
        ? item.cardData['score'] as double?
        : item.series?.score;
    return TvFocusable(
      onPressed: () => onOpen(context, item),
      borderRadius: BorderRadius.circular(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  buildNetworkImage(
                    item.cover,
                    double.infinity,
                    double.infinity,
                  ),
                  Positioned(
                    top: 8,
                    right: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: context.tvShadowColor(0.8),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        item.displayName,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                  if (score != null && score > 0)
                    Positioned(
                      bottom: 8,
                      left: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: context.tvShadowColor(0.8),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.star,
                              color: Colors.amber,
                              size: 12,
                            ),
                            const SizedBox(width: 3),
                            Text(
                              score.toStringAsFixed(1),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            item.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.tvTextColor,
              fontSize: 14,
              fontWeight: FontWeight.w600,
              height: 1.3,
            ),
          ),
        ],
      ),
    );
  }
}

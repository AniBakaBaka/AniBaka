import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:baka/features/watch_party/watch_party_models.dart';
import 'package:baka/features/watch_party/watch_party_room.dart';
import 'package:baka/features/watch_party/watch_party_service.dart';
import 'package:baka/features/watch_party/watch_party_widgets.dart';
import 'package:baka/widgets/settings/player_panel.dart';

class WatchPartySheet extends StatelessWidget {
  const WatchPartySheet({required this.service, this.avatarUrl, super.key});
  final WatchPartyService service;
  final String? avatarUrl;

  /// 和弹幕/播放器设置一样，走右侧半透明浮层。
  static Future<void> show(
    BuildContext context,
    WatchPartyService service, {
    String? avatarUrl,
  }) => showPlayerSettingsPanel(
    context,
    WatchPartySheet(service: service, avatarUrl: avatarUrl),
  );

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<WatchPartyViewState>(
        valueListenable: service.state,
        builder: (context, state, _) {
          return state.snapshot == null
              ? PanelContainer(
                  title: '一起看',
                  child: _EntryView(service: service, avatarUrl: avatarUrl),
                )
              : WatchPartyRoom(
                  key: ValueKey(state.snapshot!.roomId),
                  service: service,
                  state: state,
                  avatarUrl: avatarUrl,
                );
        },
      );
}

enum _EntryMode { create, join }

class _EntryView extends StatefulWidget {
  const _EntryView({required this.service, required this.avatarUrl});
  final String? avatarUrl;
  final WatchPartyService service;

  @override
  State<_EntryView> createState() => _EntryViewState();
}

class _EntryViewState extends State<_EntryView> {
  final _invite = TextEditingController();
  late final TextEditingController _nickname;
  final _nicknameFocus = FocusNode();
  _EntryMode _mode = _EntryMode.create;
  int _pasteRequest = 0;
  String _error = '';
  @override
  void initState() {
    super.initState();
    _nickname = TextEditingController(text: widget.service.currentNickname());
  }

  @override
  void dispose() {
    _invite.dispose();
    _nickname.dispose();
    _nicknameFocus.dispose();
    super.dispose();
  }

  bool get _busy =>
      widget.service.state.value.status ==
      WatchPartyConnectionStatus.connecting;
  Future<void> _connect() async {
    if (_busy) return;
    final mode = _mode;
    final code = mode == _EntryMode.join
        ? WatchPartyInvite.codeFromValue(_invite.text)
        : null;
    if (mode == _EntryMode.join && code == null) {
      setState(() => _error = '请输入有效的邀请码或邀请链接');
      return;
    }
    _pasteRequest++;
    FocusScope.of(context).unfocus();
    setState(() => _error = '');
    try {
      if (mode == _EntryMode.create) {
        await widget.service.createRoom();
      } else {
        await widget.service.joinInvite(code!, nickname: _nickname.text);
      }
    } catch (error) {
      if (mounted) setState(() => _error = partyErrorText(error));
    }
  }

  Future<void> _pasteInvite() async {
    final request = ++_pasteRequest;
    final draft = _invite.text;
    bool stillCurrent() =>
        mounted && request == _pasteRequest && !_busy && _invite.text == draft;
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      if (!stillCurrent()) return;
      final text = data?.text?.trim() ?? '';
      if (text.isEmpty) {
        setState(() => _error = '剪贴板中没有邀请内容');
        return;
      }
      _invite.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      setState(() => _error = '');
    } catch (_) {
      if (stillCurrent()) setState(() => _error = '无法读取剪贴板，请手动输入邀请');
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.service.state.value;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final joining = _mode == _EntryMode.join;
    final error = _error.isNotEmpty ? _error : state.error;
    final current = joining ? null : widget.service.currentMedia;
    final inviteBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(24),
      borderSide: BorderSide.none,
    );
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        SegmentedButton<_EntryMode>(
          segments: const [
            ButtonSegment(value: _EntryMode.create, label: Text('创建房间')),
            ButtonSegment(value: _EntryMode.join, label: Text('加入房间')),
          ],
          selected: {_mode},
          onSelectionChanged: _busy
              ? null
              : (selection) {
                  FocusScope.of(context).unfocus();
                  setState(() {
                    _pasteRequest++;
                    _mode = selection.single;
                    _error = '';
                  });
                },
        ),
        const SizedBox(height: 16),
        Image.asset(
          joining
              ? 'assets/watch_party_join.png'
              : 'assets/watch_party_create.png',
          height: 108,
          cacheHeight: (108 * MediaQuery.devicePixelRatioOf(context)).ceil(),
          excludeFromSemantics: true,
          fit: BoxFit.contain,
        ),
        const SizedBox(height: 20),
        Text(
          joining ? '输入邀请，加入好友' : '和朋友，同步看',
          textAlign: joining ? TextAlign.start : TextAlign.center,
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          joining ? '支持邀请链接或邀请码' : '播放、暂停与进度一起同步',
          textAlign: joining ? TextAlign.start : TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 20),
        if (joining) ...[
          TextField(
            key: const ValueKey('party-invite-input'),
            controller: _invite,
            enabled: !_busy,
            autocorrect: false,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              labelText: '邀请链接或邀请码',
              hintText: '粘贴好友发来的邀请',
              filled: true,
              fillColor: colors.surfaceContainerHigh,
              border: inviteBorder,
              enabledBorder: inviteBorder,
              focusedBorder: inviteBorder.copyWith(
                borderSide: BorderSide(color: colors.primary, width: 2),
              ),
              contentPadding: const EdgeInsets.all(20),
              suffixIcon: Padding(
                padding: const EdgeInsets.only(right: 8),
                child: IconButton(
                  tooltip: '粘贴邀请',
                  onPressed: _busy ? null : _pasteInvite,
                  icon: const Icon(Icons.content_paste_rounded),
                ),
              ),
            ),
            onSubmitted: (_) => _connect(),
          ),
          const SizedBox(height: 12),
        ] else ...[
          PartyMediaCard(
            media: current,
            coverUrl: widget.service.currentCoverImageUrl,
            caption: current == null ? '请先打开要观看的视频' : '当前视频',
          ),
          const SizedBox(height: 16),
        ],
        Material(
          color: colors.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(24),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _nickname,
                  builder: (context, value, _) => PartyAvatar(
                    imageUrl: widget.avatarUrl,
                    name: joining
                        ? value.text
                        : widget.service.currentNickname(),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: joining
                      ? TextField(
                          key: const ValueKey('party-nickname-input'),
                          controller: _nickname,
                          focusNode: _nicknameFocus,
                          readOnly: _busy,
                          maxLength: 16,
                          textInputAction: TextInputAction.done,
                          decoration: const InputDecoration(
                            labelText: '昵称',
                            counterText: '',
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            isDense: true,
                          ),
                          onSubmitted: (_) => _nicknameFocus.unfocus(),
                        )
                      : Text(
                          '以 ${widget.service.currentNickname()} 的身份加入',
                          style: theme.textTheme.bodyMedium,
                        ),
                ),
                if (joining)
                  IconButton(
                    tooltip: '编辑昵称',
                    onPressed: _busy ? null : _nicknameFocus.requestFocus,
                    icon: const Icon(Icons.edit_rounded),
                  ),
              ],
            ),
          ),
        ),
        if (joining)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
            child: Text(
              '这个名字会显示在房间里',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
        if (error.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: PartyNotice(message: error),
          ),
        const SizedBox(height: 20),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _invite,
          builder: (_, value, _) => FilledButton.icon(
            key: const ValueKey('party-connect'),
            onPressed:
                _busy || (joining ? value.text.trim().isEmpty : current == null)
                ? null
                : _connect,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
              backgroundColor: colors.primary,
              foregroundColor: colors.onPrimary,
            ),
            icon: _busy
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(
                    joining ? Icons.arrow_forward_rounded : Icons.add_rounded,
                  ),
            label: Text(
              _busy
                  ? (joining ? '正在加入…' : '正在创建…')
                  : joining
                  ? '加入房间'
                  : '创建房间',
            ),
          ),
        ),
        if (!joining)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              '创建后分享邀请，好友即可加入',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }
}

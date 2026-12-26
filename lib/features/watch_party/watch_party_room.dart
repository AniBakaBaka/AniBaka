import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'package:baka/features/watch_party/watch_party_models.dart';
import 'package:baka/features/watch_party/watch_party_service.dart';
import 'package:baka/features/watch_party/watch_party_widgets.dart';
import 'package:baka/utils/toast_utils.dart';
import 'package:baka/widgets/settings/player_panel.dart';

enum _RoomPage { chat, members, invite }

class WatchPartyRoom extends StatefulWidget {
  const WatchPartyRoom({
    required this.service,
    required this.state,
    required this.avatarUrl,
    super.key,
  });
  final WatchPartyService service;
  final WatchPartyViewState state;
  final String? avatarUrl;
  @override
  State<WatchPartyRoom> createState() => _WatchPartyRoomState();
}

class _WatchPartyRoomState extends State<WatchPartyRoom> {
  final _chat = TextEditingController();
  final _scroll = ScrollController();
  _RoomPage _page = _RoomPage.chat;
  bool _nearBottom = true;
  bool _unread = false;
  bool _leaving = false;
  String _error = '';
  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void didUpdateWidget(covariant WatchPartyRoom oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.state.snapshot!.chat.lastOrNull?.id;
    final snapshot = widget.state.snapshot!;
    final after = snapshot.chat.lastOrNull;
    if (after != null && before != after.id) {
      if (_nearBottom || after.memberId == snapshot.selfId) {
        _scrollToLatest();
      } else {
        _unread = true;
      }
    }
  }

  @override
  void dispose() {
    _chat.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    _nearBottom = _scroll.offset < 64;
    if (_nearBottom && _unread) setState(() => _unread = false);
  }

  void _scrollToLatest() {
    _nearBottom = true;
    _unread = false;
    if (_scroll.hasClients && _scroll.offset != 0) _scroll.jumpTo(0);
  }

  void _openPage(_RoomPage page) {
    FocusScope.of(context).unfocus();
    setState(() => _page = page);
  }

  void _send() {
    if (!_canSend) return;
    widget.service.sendChat(_chat.text);
    HapticFeedback.lightImpact();
    _chat.clear();
    setState(_scrollToLatest);
  }

  bool get _canSend =>
      widget.state.connected &&
      _chat.text.trim().isNotEmpty &&
      (!_chat.value.composing.isValid || _chat.value.composing.isCollapsed);

  Future<void> _leave({required bool close}) async {
    if (_leaving) return;
    setState(() {
      _leaving = true;
      _error = '';
    });
    try {
      if (close) {
        await widget.service.closeRoom();
      } else {
        await widget.service.leave();
      }
    } catch (error) {
      if (mounted) setState(() => _error = partyErrorText(error));
    } finally {
      if (mounted) setState(() => _leaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final snapshot = widget.state.snapshot!;
    final chatPage = _page == _RoomPage.chat;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (chatPage) {
            closePlayerSettingsPanel(context);
          } else {
            _openPage(_RoomPage.chat);
          }
        },
      },
      child: PopScope(
        canPop: chatPage,
        onPopInvokedWithResult: (didPop, result) {
          if (!didPop) _openPage(_RoomPage.chat);
        },
        child: PanelContainer(
          title: switch (_page) {
            _RoomPage.chat => '一起看',
            _RoomPage.members => '房间成员',
            _RoomPage.invite => '邀请好友',
          },
          actions: [
            if (!chatPage)
              IconButton(
                tooltip: '返回聊天',
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: () => _openPage(_RoomPage.chat),
              )
            else ...[
              IconButton(
                tooltip: '邀请好友',
                icon: const Icon(Icons.person_add_alt_1_rounded),
                onPressed: () => _openPage(_RoomPage.invite),
              ),
              Semantics(
                label: '房间成员，${snapshot.members.length}人',
                button: true,
                child: FilledButton.tonalIcon(
                  key: const ValueKey('party-members'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(56, 40),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  onPressed: () => _openPage(_RoomPage.members),
                  icon: const Icon(Icons.group_rounded, size: 18),
                  label: Text('${snapshot.members.length}'),
                ),
              ),
              PopupMenuButton<String>(
                tooltip: '房间选项',
                style: IconButton.styleFrom(
                  backgroundColor: colors.surfaceContainerHigh,
                ),
                enabled: !_leaving,
                onSelected: (value) => _leave(close: value == 'close'),
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'leave', child: Text('离开房间')),
                  if (snapshot.isOwner)
                    PopupMenuItem(
                      value: 'close',
                      child: Text(
                        '结束房间',
                        style: TextStyle(color: colors.error),
                      ),
                    ),
                ],
              ),
            ],
          ],
          child: switch (_page) {
            _RoomPage.members => _MembersView(
              snapshot,
              avatarUrl: widget.avatarUrl,
              onSetController: widget.state.connected
                  ? widget.service.setController
                  : null,
            ),
            _RoomPage.invite => _InviteView(
              invite: widget.state.invite!,
              isOwner: snapshot.isOwner,
            ),
            _RoomPage.chat => LayoutBuilder(
              builder: (_, constraints) =>
                  _buildChat(constraints.maxHeight < 360),
            ),
          },
        ),
      ),
    );
  }

  Widget _buildChat(bool compact) {
    final colors = Theme.of(context).colorScheme;
    final snapshot = widget.state.snapshot!;
    final connected = widget.state.connected;
    final error = _error.isEmpty ? widget.state.error : _error;
    final caption = connected
        ? (snapshot.canControl ? '你可以控制播放' : '观众模式')
        : '连接已断开，正在重连…';
    return Column(
      children: [
        if (!compact)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: PartyMediaCard(
              media: snapshot.media,
              coverUrl: widget.service.matchesAttachedMedia(snapshot.media)
                  ? widget.service.currentCoverImageUrl
                  : null,
              caption: caption,
              statusIcon: !connected
                  ? Icons.sync_rounded
                  : snapshot.canControl
                  ? Icons.verified_user_rounded
                  : Icons.visibility_outlined,
            ),
          )
        else if (!connected)
          Text(caption, style: TextStyle(color: colors.primary)),
        if (error.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: PartyNotice(message: error),
          ),
        Expanded(
          child: Stack(
            children: [
              if (snapshot.chat.isEmpty)
                Center(
                  child: Text(
                    '邀请好友，聊聊正在看的这一集',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: colors.onSurfaceVariant),
                  ),
                )
              else
                ListView.builder(
                  key: PageStorageKey(snapshot.roomId),
                  controller: _scroll,
                  // Read the shared history backwards so the newest row
                  // stays at offset zero, including keyboard resizes.
                  reverse: true,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  itemCount: snapshot.chat.length,
                  itemBuilder: (_, reverseIndex) {
                    final index = snapshot.chat.length - 1 - reverseIndex;
                    final message = snapshot.chat[index];
                    bool sameAuthor(WatchPartyChatMessage other) =>
                        other.memberId == message.memberId &&
                        other.username == message.username;
                    return _MessageBubble(
                      key: ValueKey(message.id),
                      message: message,
                      isSelf: message.memberId == snapshot.selfId,
                      first:
                          index == 0 || !sameAuthor(snapshot.chat[index - 1]),
                      last:
                          index == snapshot.chat.length - 1 ||
                          !sameAuthor(snapshot.chat[index + 1]),
                    );
                  },
                ),
              if (_unread)
                Positioned(
                  bottom: 8,
                  right: 16,
                  child: FilledButton.tonalIcon(
                    onPressed: () {
                      setState(_scrollToLatest);
                    },
                    icon: const Icon(Icons.arrow_downward_rounded, size: 18),
                    label: const Text('新消息'),
                  ),
                ),
            ],
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(16, 8, 16, compact ? 12 : 24),
          child: Material(
            key: const ValueKey('party-composer-island'),
            color: colors.surfaceContainerHigh,
            elevation: 2,
            shadowColor: Colors.black26,
            borderRadius: BorderRadius.circular(32),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 8, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('party-message-input'),
                      controller: _chat,
                      minLines: 1,
                      maxLines: compact ? 2 : 3,
                      maxLength: 150,
                      textInputAction: TextInputAction.send,
                      style: Theme.of(context).textTheme.bodyLarge,
                      decoration: InputDecoration(
                        hintText: widget.state.connected
                            ? '聊点什么…'
                            : '重连中，草稿会保留',
                        counterText: '',
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        filled: false,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          vertical: 12,
                        ),
                      ),
                      onSubmitted: (_) => _send(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _chat,
                    builder: (_, _, _) => IconButton.filled(
                      tooltip: '发送消息',
                      onPressed: _canSend ? _send : null,
                      style: IconButton.styleFrom(
                        minimumSize: const Size(48, 48),
                        backgroundColor: colors.primary,
                        foregroundColor: colors.onPrimary,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                      ),
                      icon: const Icon(Icons.send_rounded),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({
    required this.message,
    required this.isSelf,
    required this.first,
    required this.last,
    super.key,
  });
  final WatchPartyChatMessage message;
  final bool isSelf;
  final bool first;
  final bool last;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final shape = BorderRadius.only(
      topLeft: Radius.circular(!isSelf && !first ? 4 : 24),
      bottomLeft: Radius.circular(!isSelf && !last ? 4 : 24),
      topRight: Radius.circular(isSelf && !first ? 4 : 24),
      bottomRight: Radius.circular(isSelf && !last ? 4 : 24),
    );
    return Padding(
      padding: EdgeInsets.only(top: first ? 16 : 3),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          mainAxisAlignment: isSelf
              ? MainAxisAlignment.end
              : MainAxisAlignment.start,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!isSelf) ...[
              SizedBox(
                width: 32,
                child: first
                    ? Padding(
                        padding: const EdgeInsets.only(top: 22),
                        child: PartyAvatar(name: message.username, radius: 16),
                      )
                    : null,
              ),
              const SizedBox(width: 12),
            ],
            Flexible(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: constraints.maxWidth * .84,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!isSelf && first) ...[
                      Text(
                        message.username,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 4),
                    ],
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: isSelf
                            ? colors.primaryContainer
                            : colors.surfaceContainerHigh,
                        borderRadius: shape,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        child: Text(
                          message.message,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            color: isSelf
                                ? colors.onPrimaryContainer
                                : colors.onSurface,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MembersView extends StatelessWidget {
  const _MembersView(
    this.snapshot, {
    required this.avatarUrl,
    required this.onSetController,
  });
  final WatchPartySnapshot snapshot;
  final String? avatarUrl;
  final void Function(String, bool)? onSetController;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
          sliver: SliverList.list(
            children: [
              Text(
                '${snapshot.members.length} 人在房间中',
                style: TextStyle(color: colors.primary),
              ),
              const SizedBox(height: 8),
              if (snapshot.isOwner)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Text(
                    '开启成员开关，允许对方控制播放',
                    style: TextStyle(color: colors.onSurfaceVariant),
                  ),
                ),
            ],
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          sliver: SliverList.builder(
            itemCount: snapshot.members.length,
            itemBuilder: (context, index) {
              final member = snapshot.members[index];
              final self = member.id == snapshot.selfId;
              return Material(
                color: colors.surfaceContainerHigh,
                borderRadius: BorderRadius.vertical(
                  top: index == 0 ? const Radius.circular(24) : Radius.zero,
                  bottom: index == snapshot.members.length - 1
                      ? const Radius.circular(24)
                      : Radius.zero,
                ),
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 4,
                  ),
                  leading: PartyAvatar(
                    name: member.name,
                    imageUrl: self ? avatarUrl : null,
                  ),
                  title: Text('${member.name}${self ? '（你）' : ''}'),
                  subtitle: Text(
                    '${member.id == snapshot.ownerId ? '房主 · ' : ''}${member.protocol == 'syncplay'
                        ? 'Syncplay'
                        : member.verified
                        ? 'AniBaka · 已验证'
                        : 'AniBaka'}\n${member.controller ? '可控制播放' : '观众'}',
                  ),
                  trailing: snapshot.isOwner && !self
                      ? Switch(
                          value: member.controller,
                          onChanged: onSetController == null
                              ? null
                              : (value) => onSetController!(member.id, value),
                        )
                      : Icon(
                          member.controller
                              ? Icons.verified_user_rounded
                              : Icons.visibility_outlined,
                          color: colors.primary,
                        ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _InviteView extends StatelessWidget {
  const _InviteView({required this.invite, required this.isOwner});
  final WatchPartyInvite invite;
  final bool isOwner;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final includePassword = isOwner && invite.controllerPassword.isNotEmpty;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: [
        Text(
          '邀请好友，同步观看',
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w600,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 20),
        Center(
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(24),
            ),
            child: QrImageView(
              data: invite.inviteUrl,
              size: 144,
              backgroundColor: Colors.white,
            ),
          ),
        ),
        const SizedBox(height: 20),
        FilledButton.icon(
          onPressed: () => _copy(invite.inviteUrl),
          style: FilledButton.styleFrom(
            backgroundColor: colors.primary,
            foregroundColor: colors.onPrimary,
          ),
          icon: const Icon(Icons.link_rounded),
          label: const Text('复制邀请链接'),
        ),
        const SizedBox(height: 12),
        _copyTile(context, '邀请码', invite.inviteCode),
        const SizedBox(height: 16),
        Material(
          color: colors.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(24),
          clipBehavior: Clip.antiAlias,
          child: ExpansionTile(
            title: const Text('使用 Syncplay 客户端'),
            subtitle: const Text('服务器、房间及控制密码'),
            shape: const Border(),
            collapsedShape: const Border(),
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            children: [
              _copyTile(
                context,
                '服务器',
                '${invite.syncplayHost}:${invite.syncplayPort}',
              ),
              _copyTile(context, '房间名称', invite.syncplayRoom),
              if (includePassword)
                _copyTile(context, '控制密码（房主）', invite.controllerPassword),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () => _copy(
                  '服务器: ${invite.syncplayHost}:${invite.syncplayPort}\n房间: ${invite.syncplayRoom}${includePassword ? '\n密码: ${invite.controllerPassword}' : ''}',
                ),
                icon: const Icon(Icons.copy_all_rounded),
                label: const Text('复制全部 Syncplay 配置'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _copyTile(BuildContext context, String label, String value) =>
      ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 8),
        title: Text(label, style: Theme.of(context).textTheme.labelMedium),
        subtitle: SelectableText(value),
        trailing: IconButton(
          tooltip: '复制$label',
          onPressed: () => _copy(value),
          icon: const Icon(Icons.copy_rounded, size: 20),
        ),
      );
  Future<void> _copy(String text) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      showSnackBar('已复制到剪贴板');
    } catch (_) {
      showSnackBar('复制失败，请长按内容复制', isError: true);
    }
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/chat.dart';
import '../api/client.dart';
import '../api/custom_sources_api.dart';
import '../widgets/chat_approvals.dart';
import 'source_login_view.dart';
import '../providers/chat_provider.dart';
import '../theme/app_theme.dart';

class ChatView extends StatefulWidget {
  const ChatView({super.key});

  @override
  State<ChatView> createState() => _ChatViewState();
}

class _ChatViewState extends State<ChatView> {
  final _controller = TextEditingController();
  final _scrollController = ScrollController();
  String _tailSignature = '';

  @override
  void dispose() {
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Consumer<ChatProvider>(
      builder: (context, provider, _) {
        final turns = provider.turns;
        _scheduleHistoryScroll(turns);
        return LayoutBuilder(
          builder: (context, constraints) {
            // Scaffold can consume viewInsets before this subtree sees them,
            // so read both the root view and the constrained body viewport.
            final platformView = View.of(context);
            final platformKeyboardVisible =
                platformView.viewInsets.bottom / platformView.devicePixelRatio >
                1;
            final accessibilityChrome =
                MediaQuery.textScalerOf(context).scale(1) > 1.8;
            final compactViewport =
                platformKeyboardVisible ||
                MediaQuery.viewInsetsOf(context).bottom > 0 ||
                constraints.maxHeight < 560;
            return Column(
              children: [
                if (!compactViewport) _badgePreferenceRow(context, provider),
                if (!compactViewport && accessibilityChrome)
                  _compactHeader(context, provider, turns.length),
                if (provider.pendingCount > 0 && !compactViewport)
                  accessibilityChrome || constraints.maxWidth < 600
                      ? _compactPendingButton(context, provider)
                      : ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: constraints.maxHeight * 0.35,
                          ),
                          child: SingleChildScrollView(
                            child: _pendingPanel(context, provider),
                          ),
                        ),
                const ChatApprovalsButton(),
                if (provider.error.isNotEmpty) _errorBanner(context, provider),
                if (provider.dialogueContext != null)
                  _dialogueContextBar(context, provider)
                else if (provider.composeContext.active)
                  _composeContextBar(context, provider),
                Expanded(
                  child: _buildMessages(context, provider, theme, turns),
                ),
                if (provider.responding) _thinkingBar(context, provider),
                _buildInputBar(context, provider, compact: compactViewport),
              ],
            );
          },
        );
      },
    );
  }

  Widget _compactHeader(
    BuildContext context,
    ChatProvider provider,
    int turnCount,
  ) {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      padding: const EdgeInsets.fromLTRB(12, 5, 4, 5),
      decoration: BoxDecoration(
        color: context.appColors.surface.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(AppRadius.medium),
        border: Border.all(color: context.appColors.line),
      ),
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.4,
        child: Row(
          children: [
            Icon(
              Icons.chat_bubble_rounded,
              size: 20,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                '和阿B聊聊 · $turnCount 条记录',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            IconButton(
              tooltip: '刷新共享历史',
              onPressed: provider.loading ? null : provider.loadTurns,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
      ),
    );
  }

  /// 「对话」Tab 顶部的快捷开关：控制底部导航是否显示待聊数量红点。
  /// 默认关闭，偏好由 ChatProvider 持久化到 SharedPreferences。
  Widget _badgePreferenceRow(BuildContext context, ChatProvider provider) {
    final colors = context.appColors;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 0),
      padding: const EdgeInsets.fromLTRB(12, 0, 4, 0),
      decoration: BoxDecoration(
        color: colors.surface.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(AppRadius.medium),
        border: Border.all(color: colors.line),
      ),
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.4,
        child: Row(
          children: [
            Icon(Icons.circle, size: 8, color: AppColors.brandStrong),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '对话标签红点',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
            Tooltip(
              message: provider.showPendingBadge
                  ? '关闭后「对话」标签不再显示待聊数量'
                  : '开启后在「对话」标签显示待聊数量',
              child: Switch.adaptive(
                key: const Key('chatPendingBadgeToggle'),
                value: provider.showPendingBadge,
                onChanged: (value) =>
                    unawaited(provider.setShowPendingBadge(value)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _compactPendingButton(BuildContext context, ChatProvider provider) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      child: SizedBox(
        width: double.infinity,
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.4,
          child: FilledButton.tonalIcon(
            onPressed: () => _showPendingSheet(context, provider),
            icon: const Icon(Icons.pending_actions_rounded, size: 18),
            label: Text('${provider.pendingCount} 条待聊确认'),
          ),
        ),
      ),
    );
  }

  Future<void> _showPendingSheet(BuildContext context, ChatProvider provider) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheetContext) => Consumer<ChatProvider>(
        builder: (context, current, _) => SingleChildScrollView(
          padding: const EdgeInsets.only(top: 12, bottom: 20),
          child: _pendingPanel(sheetContext, current, dismissOnOpen: true),
        ),
      ),
    );
  }

  Widget _pendingPanel(
    BuildContext context,
    ChatProvider provider, {
    bool dismissOnOpen = false,
  }) {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      decoration: BoxDecoration(
        color: context.appColors.lavenderSoft.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(AppRadius.large),
        border: Border.all(
          color: Theme.of(
            context,
          ).colorScheme.secondary.withValues(alpha: 0.18),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
        leading: Container(
          width: 36,
          height: 36,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: context.appColors.surface.withValues(alpha: 0.82),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(
            Icons.pending_actions_rounded,
            size: 20,
            color: Theme.of(context).colorScheme.secondary,
          ),
        ),
        title: Text('待聊确认（${provider.pendingCount}）'),
        subtitle: const Text('来自插件、桌面端和后台认知的共享工作列表'),
        children: [
          if (provider.error.isNotEmpty)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                provider.error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          ...provider.pendingConfirmations.map(
            (item) => _pendingItem(
              context,
              provider,
              item,
              dismissOnOpen: dismissOnOpen,
            ),
          ),
        ],
      ),
    );
  }

  Widget _pendingItem(
    BuildContext context,
    ChatProvider provider,
    PendingConfirmation item, {
    bool dismissOnOpen = false,
  }) {
    final busy = provider.confirmationBusy(item.ref);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _scopeChip(context, item.kind == 'confusion' ? '疑惑' : '阿B 的猜测'),
                const Spacer(),
                if (item.confidence > 0)
                  Text(
                    '置信 ${(item.confidence * 100).round()}%',
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
              ],
            ),
            const SizedBox(height: 7),
            Text(
              item.title,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            if (item.observation.isNotEmpty) ...[
              const SizedBox(height: 5),
              Text(
                item.observation,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 7),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.tonalIcon(
                onPressed: busy
                    ? null
                    : () => _openConfirmation(
                        context,
                        provider,
                        item,
                        dismissOnOpen: dismissOnOpen,
                      ),
                icon: busy
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.forum_outlined, size: 16),
                label: Text(
                  provider.confirmationWaiting(item.ref)
                      ? '等待后台整理…'
                      : busy
                      ? '正在打开…'
                      : '放进对话',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _errorBanner(BuildContext context, ChatProvider provider) {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.error.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadius.medium),
      ),
      child: Row(
        children: [
          Icon(
            Icons.error_outline,
            color: Theme.of(context).colorScheme.error,
            size: 18,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(provider.error, style: const TextStyle(fontSize: 12)),
          ),
          IconButton(
            onPressed: provider.clearError,
            icon: const Icon(Icons.close, size: 17),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }

  Widget _dialogueContextBar(BuildContext context, ChatProvider provider) {
    final selected = provider.dialogueContext!;
    return _contextBar(
      context,
      label: selected.kind == 'confusion' ? '正在回复疑惑' : '正在回复阿B 的猜测',
      title: selected.title,
      onClear: provider.clearDialogueContext,
    );
  }

  Widget _composeContextBar(BuildContext context, ChatProvider provider) {
    final selected = provider.composeContext;
    final label = switch (selected.scope) {
      'delight' => '正在聊惊喜推荐',
      'probe' => '正在聊兴趣探测',
      'avoidance_probe' => '正在聊避雷探测',
      _ => '上下文对话',
    };
    return _contextBar(
      context,
      label: label,
      title: selected.subjectTitle,
      onClear: provider.clearComposeContext,
    );
  }

  Widget _contextBar(
    BuildContext context, {
    required String label,
    required String title,
    required VoidCallback onClear,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
      color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.08),
      child: Row(
        children: [
          Icon(
            Icons.reply,
            size: 18,
            color: Theme.of(context).colorScheme.primary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: Theme.of(context).textTheme.labelSmall),
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          TextButton(onPressed: onClear, child: const Text('清除')),
        ],
      ),
    );
  }

  Widget _buildMessages(
    BuildContext context,
    ChatProvider provider,
    ThemeData theme,
    List<ChatTurn> turns,
  ) {
    if (provider.loading && turns.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (turns.isEmpty) {
      return RefreshIndicator(
        onRefresh: provider.loadTurns,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            SizedBox(
              height: 300,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.chat_outlined,
                    size: 48,
                    color: context.appColors.lineStrong,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '和 AI 聊聊你的口味、猜测和疑惑',
                    style: TextStyle(
                      color: context.appColors.inkMuted,
                      fontSize: 14,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.metrics.extentAfter < 200 && provider.hasMoreHistory) {
          unawaited(provider.loadOlderTurns());
        }
        return false;
      },
      child: RefreshIndicator(
        onRefresh: provider.loadTurns,
        child: ListView.builder(
          controller: _scrollController,
          reverse: true,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
          itemCount: turns.length + (provider.loadingOlder ? 1 : 0),
          itemBuilder: (context, index) {
            if (provider.loadingOlder && index == turns.length) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Center(
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              );
            }
            final turn = turns[turns.length - index - 1];
            if (turn.isCard || turn.isQuestion) {
              return _dialogueCard(context, provider, turn);
            }
            return _messageTurn(context, provider, turn, theme);
          },
        ),
      ),
    );
  }

  Widget _messageTurn(
    BuildContext context,
    ChatProvider provider,
    ChatTurn turn,
    ThemeData theme,
  ) {
    final hasResponse = turn.reply.isNotEmpty && !turn.hasError;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (turn.replyToTurnId.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 52, bottom: 4),
            child: Text('↪ 回复一条确认上下文', style: theme.textTheme.labelSmall),
          ),
        if (turn.scope != 'chat')
          Align(
            alignment: Alignment.centerRight,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: _scopeChip(context, _scopeLabel(turn.scope)),
            ),
          ),
        if (turn.message.isNotEmpty)
          Align(
            alignment: Alignment.centerRight,
            child: Container(
              margin: EdgeInsets.only(bottom: hasResponse ? 8 : 12),
              constraints: BoxConstraints(
                maxWidth: MediaQuery.sizeOf(context).width * 0.78,
              ),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFFCE3E6B), AppColors.brandStrong],
                ),
                borderRadius: BorderRadius.circular(
                  18,
                ).copyWith(bottomRight: const Radius.circular(4)),
              ),
              child: Text(
                turn.message,
                style: const TextStyle(color: Colors.white, fontSize: 14),
              ),
            ),
          ),
        if (hasResponse)
          Align(
            alignment: Alignment.centerLeft,
            child: Container(
              margin: const EdgeInsets.only(bottom: 12),
              constraints: BoxConstraints(
                maxWidth: MediaQuery.sizeOf(context).width * 0.82,
              ),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: context.appColors.surface,
                borderRadius: BorderRadius.circular(
                  18,
                ).copyWith(bottomLeft: const Radius.circular(4)),
                border: Border.all(color: context.appColors.line),
              ),
              child: _markdown(theme, turn.reply),
            ),
          )
        else if (turn.status == 'cancelled')
          const Text('回复已停止')
        else if (turn.isPending)
          Align(
            alignment: Alignment.centerLeft,
            child: Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 13,
                    height: 13,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(width: 8),
                  Text('后台处理中…', style: TextStyle(fontSize: 12)),
                ],
              ),
            ),
          ),
        if (provider.canStopHistoryTurn(turn))
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => provider.cancelResponse(turn),
              child: const Text('停止回复'),
            ),
          ),
        for (final href in turn.sourceLoginLinks)
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () => _openLink(href),
              icon: const Icon(Icons.login),
              label: const Text('在 APP 中登录来源'),
            ),
          ),
        if (turn.hasError)
          Align(
            alignment: Alignment.centerLeft,
            child: Container(
              margin: const EdgeInsets.only(bottom: 12),
              constraints: BoxConstraints(
                maxWidth: MediaQuery.sizeOf(context).width * 0.82,
              ),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.error.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    turn.error.isNotEmpty ? turn.error : '出错了，请重试',
                    style: TextStyle(color: theme.colorScheme.error),
                  ),
                  TextButton(
                    onPressed: () {
                      _controller.text = turn.message;
                      _controller.selection = TextSelection.collapsed(
                        offset: _controller.text.length,
                      );
                    },
                    child: const Text('放回输入框'),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _dialogueCard(
    BuildContext context,
    ChatProvider provider,
    ChatTurn turn,
  ) {
    final busy = provider.cardBusy(turn.turnId);
    final title = turn.cardTitle.isNotEmpty ? turn.cardTitle : turn.message;
    final isQuestion = turn.isQuestion || turn.cardKind == 'confusion';
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: isQuestion
              ? [
                  Theme.of(
                    context,
                  ).colorScheme.secondary.withValues(alpha: 0.12),
                  context.appPositive.withValues(alpha: 0.06),
                ]
              : [
                  Theme.of(context).colorScheme.primary.withValues(alpha: 0.12),
                  Theme.of(
                    context,
                  ).colorScheme.secondary.withValues(alpha: 0.06),
                ],
        ),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(
          color:
              (isQuestion
                      ? Theme.of(context).colorScheme.secondary
                      : Theme.of(context).colorScheme.primary)
                  .withValues(alpha: 0.18),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _scopeChip(context, isQuestion ? '待厘清的疑惑' : '阿B 的猜测'),
              const Spacer(),
              if (turn.cardState.isNotEmpty)
                Text(
                  _cardStateLabel(turn.cardState),
                  style: Theme.of(context).textTheme.labelSmall,
                ),
            ],
          ),
          const SizedBox(height: 9),
          Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
          if (turn.evidence.isNotEmpty)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 4),
              dense: true,
              title: Text('依据 ${turn.evidence.length} 条'),
              children: turn.evidence
                  .map(
                    (item) => Padding(
                      padding: const EdgeInsets.only(bottom: 5),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('• '),
                          Expanded(
                            child: Text(
                              item,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                  .toList(),
            ),
          const SizedBox(height: 8),
          if (turn.cardTerminal)
            Text(
              '这条已处理：${_cardStateLabel(turn.cardState)}',
              style: Theme.of(context).textTheme.bodySmall,
            )
          else if (isQuestion)
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.tonalIcon(
                onPressed: busy
                    ? null
                    : () => provider.selectDialogueContext(turn.turnId),
                icon: const Icon(Icons.reply, size: 16),
                label: const Text('聊清楚'),
              ),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children:
                  (turn.cardActions.isEmpty
                          ? const ['confirm', 'reject', 'discuss', 'defer']
                          : turn.cardActions)
                      .map(
                        (action) => OutlinedButton(
                          onPressed: busy
                              ? null
                              : () => provider.actOnCard(turn, action),
                          child: Text(_cardActionLabel(action)),
                        ),
                      )
                      .toList(),
            ),
          if (busy) ...[
            const SizedBox(height: 8),
            const LinearProgressIndicator(minHeight: 2),
          ],
        ],
      ),
    );
  }

  Widget _thinkingBar(BuildContext context, ChatProvider provider) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.4,
        child: Row(
          children: [
            const SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '正在等待共享后端回复…',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: context.appColors.inkMuted,
                ),
              ),
            ),
            TextButton(
              onPressed: provider.canStopResponse
                  ? provider.cancelResponse
                  : null,
              child: const Text('停止回复'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sourceGuideButton(BuildContext context, {bool compact = false}) {
    const label = '添加来源 · 说明与示例';
    if (compact) {
      return IconButton(
        key: const Key('chatSourceGuide'),
        tooltip: label,
        onPressed: () => _showSourceGuide(context),
        icon: const Icon(Icons.add_link_rounded),
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      );
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        key: const Key('chatSourceGuide'),
        onPressed: () => _showSourceGuide(context),
        style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
        icon: const Icon(Icons.add_link_rounded, size: 20),
        label: const Text(label),
      ),
    );
  }

  void _showSourceGuide(BuildContext context) {
    FocusScope.of(context).unfocus();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      builder: (context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: SingleChildScrollView(
                key: const Key('chatSourceGuideBody'),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '添加网站 / RSS 来源',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      '把网站或 RSS 地址发给阿B，说明想看什么。试跑确认后，就会定期采集，通过筛选的内容会进入推荐。',
                    ),
                    const SizedBox(height: 16),
                    _sourceGuideExample(
                      context,
                      '网站示例',
                      '“帮我添加这个网站：[网址]，只看轻小说相关内容。”',
                    ),
                    const SizedBox(height: 12),
                    _sourceGuideExample(
                      context,
                      'RSS 示例',
                      '“订阅这个 RSS：[订阅地址]，每天采集一次。”',
                    ),
                    const SizedBox(height: 16),
                    const Text('需要登录或验证时，阿B会引导你操作。频率、占比和启停在「设置 → 自定义来源」管理。'),
                    const SizedBox(height: 12),
                    const Text('采集问题会在来源卡提示，需要处理时也会提醒到消息铃铛；历史见「设置 → 异常记录」。'),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            TextButton(
              key: const Key('chatSourceGuideClose'),
              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('知道了'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sourceGuideExample(BuildContext context, String title, String text) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.appColors.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.medium),
        border: Border.all(color: context.appColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 4),
          Text(text),
        ],
      ),
    );
  }

  Widget _buildInputBar(
    BuildContext context,
    ChatProvider provider, {
    required bool compact,
  }) {
    final subject =
        provider.dialogueContext?.title ??
        (provider.composeContext.active
            ? provider.composeContext.subjectTitle
            : '');
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 9),
      decoration: BoxDecoration(
        color: context.appColors.surface.withValues(alpha: 0.96),
        border: Border(top: BorderSide(color: context.appColors.line)),
      ),
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.8,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!compact) _sourceGuideButton(context),
            Row(
              children: [
                if (compact) _sourceGuideButton(context, compact: true),
                Expanded(
                  child: TextField(
                    key: const Key('chatMessageInput'),
                    controller: _controller,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _send(provider),
                    decoration: InputDecoration(
                      hintText: subject.isEmpty
                          ? '说说你最近想看什么…'
                          : '聊聊「$subject」…',
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 12,
                      ),
                      fillColor: context.appColors.surfaceMuted,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  tooltip: '发送',
                  style: IconButton.styleFrom(
                    minimumSize: const Size(48, 48),
                    backgroundColor: Theme.of(context).colorScheme.primary,
                    foregroundColor: Theme.of(context).colorScheme.onPrimary,
                    disabledBackgroundColor: context.appColors.brandSoft,
                  ),
                  icon: const Icon(Icons.arrow_upward_rounded, size: 22),
                  key: const Key('chatSend'),
                  onPressed: provider.responding ? null : () => _send(provider),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _markdown(ThemeData theme, String value) {
    return MarkdownBody(
      data: value,
      selectable: true,
      shrinkWrap: true,
      onTapLink: (_, href, _) => _openLink(href),
      styleSheet: MarkdownStyleSheet(
        p: TextStyle(
          color: theme.colorScheme.onSurface,
          fontSize: 14,
          height: 1.5,
        ),
        code: TextStyle(
          color: theme.colorScheme.onSurface,
          fontSize: 13,
          backgroundColor: theme.colorScheme.surfaceContainerHigh,
          fontFamily: 'monospace',
        ),
        blockquoteDecoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(8),
        ),
        a: TextStyle(
          color: theme.colorScheme.primary,
          decoration: TextDecoration.underline,
        ),
      ),
    );
  }

  Widget _scopeChip(BuildContext context, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: context.appColors.surface.withValues(alpha: 0.8),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(label, style: const TextStyle(fontSize: 10)),
    );
  }

  String _scopeLabel(String scope) {
    return switch (scope) {
      'delight' => '惊喜推荐',
      'probe' => '兴趣探测',
      'avoidance_probe' => '避雷探测',
      'hypothesis' => '猜测卡',
      'confusion' => '疑惑',
      _ => scope,
    };
  }

  String _cardActionLabel(String action) {
    return switch (action) {
      'confirm' => '说得准',
      'reject' => '不准确',
      'discuss' => '聊一聊',
      'defer' => '先放一放',
      _ => action,
    };
  }

  String _cardStateLabel(String state) {
    return switch (state) {
      'confirmed' => '已确认',
      'rejected' => '已否认',
      'deferred' => '已暂缓',
      'revised' => '已修正',
      'processing' => '处理中',
      'retryable_error' => '可重试',
      _ => state,
    };
  }

  Future<void> _openConfirmation(
    BuildContext context,
    ChatProvider provider,
    PendingConfirmation item, {
    bool dismissOnOpen = false,
  }) async {
    final ok = await provider.openPendingConfirmation(item);
    if (!context.mounted || !ok) return;
    if (dismissOnOpen) Navigator.pop(context);
    _scrollToBottom();
  }

  Future<void> _send(ChatProvider provider) async {
    final message = _controller.text.trim();
    if (message.isEmpty) return;
    _controller.clear();
    _scrollToBottom();
    final ok = await provider.sendMessage(message);
    if (!ok && mounted && _controller.text.isEmpty) {
      _controller.text = message;
      _controller.selection = TextSelection.collapsed(offset: message.length);
    }
    _scrollToBottom();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      if (MediaQuery.disableAnimationsOf(context)) {
        _scrollController.jumpTo(_scrollController.position.minScrollExtent);
        return;
      }
      _scrollController.animateTo(
        _scrollController.position.minScrollExtent,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    });
  }

  void _scheduleHistoryScroll(List<ChatTurn> turns) {
    if (turns.isEmpty) return;
    final tail = turns.last;
    final signature = [
      tail.turnId,
      tail.status,
      tail.reply.length,
      tail.cardState,
    ].join('|');
    final initial = _tailSignature.isEmpty;
    final changed = signature != _tailSignature;
    if (!initial && !changed) return;

    final shouldFollow =
        initial ||
        !_scrollController.hasClients ||
        (_scrollController.position.pixels -
                    _scrollController.position.minScrollExtent)
                .abs() <
            240;
    _tailSignature = signature;
    if (!shouldFollow || initial) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      if (MediaQuery.disableAnimationsOf(context)) {
        _scrollController.jumpTo(_scrollController.position.minScrollExtent);
        return;
      }
      _scrollController.animateTo(
        _scrollController.position.minScrollExtent,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _openLink(String? href) async {
    if (href == null || href.isEmpty) return;
    final api = CustomSourcesApi(context.read<ApiClient>());
    final draftId = api.loginDraftId(href);
    if (draftId != null) {
      await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => SourceLoginView(api: api, draftId: draftId),
        ),
      );
      if (mounted) await context.read<ChatProvider>().loadTurns();
      return;
    }
    final uri = Uri.tryParse(href);
    if (uri == null || !['https', 'http'].contains(uri.scheme)) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }
}

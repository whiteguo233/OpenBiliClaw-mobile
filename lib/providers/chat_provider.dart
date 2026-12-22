import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/chat_api.dart';
import '../api/client.dart';
import '../models/chat.dart';

class ChatProvider extends ChangeNotifier {
  static const String showPendingBadgePreferenceKey =
      'obc.showChatPendingBadge';

  final ChatApi _api;
  final Random _random = Random();
  List<Map<String, dynamic>> _approvals = [];
  final Set<String> _busyApprovals = {};
  String approvalError = '';
  List<Map<String, dynamic>> get approvals => List.unmodifiable(_approvals);
  int get pendingApprovalCount => _approvals
      .where((a) => ['pending', 'executing', 'approved'].contains(a['status']))
      .length;
  bool approvalBusy(String id) => _busyApprovals.contains(id);
  Future<void> loadApprovals() async {
    try {
      _approvals = (await _api.fetchApprovals()).map((record) {
        if ((record['error'] ?? '').toString().isNotEmpty &&
            ['executed', 'approved'].contains(record['status'])) {
          return {...record, 'status': 'failed'};
        }
        return record;
      }).toList();
      approvalError = '';
    } on ApiException catch (e) {
      if (![404, 503].contains(e.statusCode)) approvalError = '审批加载失败：$e';
    } catch (e) {
      approvalError = '审批加载失败：$e';
    }
    _safeNotify();
  }

  Future<void> decideApproval(
    String id, {
    required bool approve,
    String reason = '',
  }) async {
    if (!_busyApprovals.add(id)) return;
    _safeNotify();
    try {
      final result = await _api.decideApproval(
        id,
        approve: approve,
        reason: reason,
      );
      if (result['approval'] is Map) {
        final record = Map<String, dynamic>.from(result['approval']);
        _approvals = [
          ..._approvals.where((a) => a['approval_id'] != id),
          record,
        ];
      }
      await loadApprovals();
    } catch (e) {
      approvalError = '审批未完成：$e';
    } finally {
      _busyApprovals.remove(id);
      _safeNotify();
    }
  }

  List<ChatTurn> _turns = [];
  List<PendingConfirmation> _pendingConfirmations = [];
  int _pendingTotal = 0;
  bool _showPendingBadge = false;
  final Set<String> _busyCardIds = {};
  final Set<String> _busyConfirmationRefs = {};
  final Set<String> _waitingConfirmationRefs = {};
  bool _loading = false;
  bool _responding = false;
  bool _syncingHistory = false;
  String _error = '';
  String _historySignature = '';
  String _pendingSignature = '';
  int _responseGeneration = 0;
  Timer? _historyTimer;
  DialogueContext? _dialogueContext;
  ChatComposeContext _composeContext = const ChatComposeContext();
  bool _disposed = false;
  static const int _historyPageSize = 30;
  static const int _historyMaxLimit = 200;
  int _historyLimit = _historyPageSize;
  bool _loadingOlder = false;
  bool _hasMoreHistory = true;

  ChatProvider(ApiClient client) : _api = ChatApi(client);

  /// Notifies listeners unless the provider has already been disposed.
  ///
  /// In-flight async work (e.g. the periodic history sync) can complete after
  /// the owning widget tree is torn down; calling [ChangeNotifier.notifyListeners]
  /// on a disposed notifier throws, so all notifications go through here.
  void _safeNotify() {
    if (_disposed) return;
    notifyListeners();
  }

  List<ChatTurn> get turns {
    const mainScopes = {
      'chat',
      'hypothesis',
      'confusion',
      'probe',
      'avoidance_probe',
    };
    return List.unmodifiable(
      _turns.where((turn) {
        if (mainScopes.contains(turn.scope)) return true;
        return turn.scope == _composeContext.scope &&
            turn.subjectId == _composeContext.subjectId;
      }),
    );
  }

  List<PendingConfirmation> get pendingConfirmations =>
      List.unmodifiable(_pendingConfirmations);

  /// 当前页待聊条目数（后端对列表有上限，用于渲染列表）。
  int get pendingCount => _pendingConfirmations.length;

  /// 完整去重后的待聊积压总数，红点展示用；旧后端缺 `total` 时回落为列表长度。
  int get pendingTotal => _pendingTotal;

  /// 是否在底部「对话」Tab 上显示待聊数量红点。默认关闭。
  bool get showPendingBadge => _showPendingBadge;

  /// 底部「对话」Tab 实际渲染的红点数量：开关关闭时恒为 0。
  int get pendingBadgeCount => _showPendingBadge ? pendingTotal : 0;

  Future<void> loadShowPendingBadge() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final next = prefs.getBool(showPendingBadgePreferenceKey) ?? false;
      if (next == _showPendingBadge) return;
      _showPendingBadge = next;
      _safeNotify();
    } catch (_) {
      // 偏好读取失败时保持默认关闭，不影响待聊数据加载。
    }
  }

  Future<void> setShowPendingBadge(bool value) async {
    if (_showPendingBadge == value) return;
    _showPendingBadge = value;
    _safeNotify();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(showPendingBadgePreferenceKey, value);
    } catch (_) {
      // 写入失败只影响下次启动的默认值，本次会话内仍然生效。
    }
  }

  bool get loading => _loading;
  bool get loadingOlder => _loadingOlder;
  bool get hasMoreHistory => _hasMoreHistory;
  bool get responding => _responding;
  String get error => _error;
  DialogueContext? get dialogueContext => _dialogueContext;
  ChatComposeContext get composeContext => _composeContext;
  bool cardBusy(String turnId) => _busyCardIds.contains(turnId);
  bool confirmationBusy(String ref) => _busyConfirmationRefs.contains(ref);
  bool confirmationWaiting(String ref) =>
      _waitingConfirmationRefs.contains(ref);

  void clearError() {
    if (_error.isEmpty) return;
    _error = '';
    _safeNotify();
  }

  Future<void> loadTurns({bool showLoading = true}) async {
    if (_syncingHistory || _loadingOlder) return;
    _syncingHistory = true;
    var changed = false;
    if (showLoading) {
      _loading = true;
      _safeNotify();
    }
    try {
      final fetched = await _api.fetchTurns(
        session: 'popup',
        limit: _historyLimit,
      );
      _hasMoreHistory =
          fetched.length >= _historyLimit && _historyLimit < _historyMaxLimit;
      final fetchedIds = fetched.map((turn) => turn.turnId).toSet();
      final localPending = _turns
          .where(
            (turn) =>
                turn.isPending &&
                turn.turnId.isNotEmpty &&
                !fetchedIds.contains(turn.turnId),
          )
          .toList();
      final nextTurns = [...fetched, ...localPending];
      final nextSignature = _turnSignature(nextTurns);
      if (nextSignature != _historySignature) {
        _turns = nextTurns;
        _historySignature = nextSignature;
        changed = true;
      }
      if (_error.isNotEmpty) {
        _error = '';
        changed = true;
      }
      changed = await _loadPendingConfirmations() || changed;
      await loadApprovals();
    } catch (error) {
      final nextError = _message(error, '对话历史加载失败');
      if (_error != nextError) {
        _error = nextError;
        changed = true;
      }
    } finally {
      _syncingHistory = false;
      final wasLoading = _loading;
      _loading = false;
      if (changed || wasLoading) _safeNotify();
    }
  }

  Future<void> loadPendingConfirmations({bool notify = true}) async {
    final changed = await _loadPendingConfirmations();
    if (changed && notify) _safeNotify();
  }

  Future<bool> _loadPendingConfirmations() async {
    try {
      final page = await _api.fetchPendingConfirmations();
      final signature = page.items
          .map((item) => '${item.kind}|${item.ref}|${item.title}')
          .join('\n');
      if (signature == _pendingSignature && page.total == _pendingTotal) {
        return false;
      }
      _pendingConfirmations = page.items;
      _pendingTotal = page.total;
      _pendingSignature = signature;
      return true;
    } catch (_) {
      // Keep the last good work-list while the backend reconnects.
      return false;
    }
  }

  /// 往上滑到历史顶部时，按页扩大后端 limit 拉取更早的对话。
  Future<void> loadOlderTurns() async {
    if (_syncingHistory || _loadingOlder || !_hasMoreHistory) return;
    if (_historyLimit >= _historyMaxLimit) return;
    _loadingOlder = true;
    _error = '';
    _safeNotify();
    try {
      final nextLimit = min(_historyLimit + _historyPageSize, _historyMaxLimit);
      final fetched = await _api.fetchTurns(session: 'popup', limit: nextLimit);
      final fetchedIds = fetched.map((turn) => turn.turnId).toSet();
      final localPending = _turns
          .where(
            (turn) =>
                turn.isPending &&
                turn.turnId.isNotEmpty &&
                !fetchedIds.contains(turn.turnId),
          )
          .toList();
      _turns = [...fetched, ...localPending];
      _historyLimit = nextLimit;
      _historySignature = _turnSignature(_turns);
      _hasMoreHistory =
          fetched.length >= nextLimit && nextLimit < _historyMaxLimit;
      _safeNotify();
    } catch (error) {
      _error = _message(error, '更多对话加载失败');
      _safeNotify();
    } finally {
      _loadingOlder = false;
      _safeNotify();
    }
  }

  void startHistorySync() {
    _historyTimer?.cancel();
    unawaited(loadTurns(showLoading: _turns.isEmpty));
    _historyTimer = Timer.periodic(
      const Duration(milliseconds: 2500),
      (_) => loadTurns(showLoading: false),
    );
  }

  void stopHistorySync() {
    _historyTimer?.cancel();
    _historyTimer = null;
  }

  void startContextualChat(
    String scope,
    String subjectId,
    String subjectTitle,
  ) {
    _dialogueContext = null;
    _composeContext = ChatComposeContext(
      scope: scope.isEmpty ? 'chat' : scope,
      subjectId: subjectId,
      subjectTitle: subjectTitle,
    );
    _safeNotify();
  }

  void clearComposeContext() {
    _composeContext = const ChatComposeContext();
    _safeNotify();
  }

  void clearDialogueContext() {
    _dialogueContext = null;
    _safeNotify();
  }

  ChatTurn? _stoppableTurn;
  bool _stopping = false;
  bool get canStopResponse =>
      _responding && _stoppableTurn != null && _canStopTurn(_stoppableTurn!);

  bool _canStopTurn(ChatTurn turn) =>
      !_stopping &&
      turn.isPending &&
      turn.scope == 'chat' &&
      turn.sessionId.isNotEmpty;

  bool canStopHistoryTurn(ChatTurn turn) =>
      _stoppableTurn?.turnId != turn.turnId && _canStopTurn(turn);

  Future<bool> sendMessage(String message) async {
    final value = message.trim();
    if (value.isEmpty || _responding) return false;
    _responding = true;
    _error = '';
    final generation = ++_responseGeneration;
    final turnId = _newTurnId();
    final replyContext = _dialogueContext;
    final contextual = _composeContext;
    final scope = replyContext == null ? contextual.scope : 'chat';
    final subjectId = replyContext == null ? contextual.subjectId : '';
    final subjectTitle = replyContext == null ? contextual.subjectTitle : '';
    final optimistic = ChatTurn(
      turnId: turnId,
      scope: scope,
      subjectId: subjectId,
      subjectTitle: subjectTitle,
      replyToTurnId: replyContext?.replyToTurnId ?? '',
      message: value,
      status: 'pending',
      createdAt: DateTime.now().toIso8601String(),
    );
    _turns.add(optimistic);
    _safeNotify();

    try {
      final started = await _api.startTurn(
        turnId: turnId,
        session: 'popup',
        scope: scope,
        subjectId: subjectId,
        subjectTitle: subjectTitle,
        replyToTurnId: replyContext?.replyToTurnId ?? '',
        message: value,
        streaming: true,
      );
      _upsertTurn(started);
      if (started.isPending) _stoppableTurn = started;
      _safeNotify();
      if (started.isPending) {
        await _streamResponse(started, generation);
      }
      if (generation == _responseGeneration) {
        await loadPendingConfirmations(notify: false);
        await loadApprovals();
      }
      return !(_turnById(turnId)?.hasError ?? false);
    } catch (error) {
      final message = _message(error, '这句没有发送成功，请重试');
      _upsertTurn(optimistic.copyWith(status: 'failed', error: message));
      _error = message;
      return false;
    } finally {
      if (generation == _responseGeneration) {
        _responding = false;
        _stoppableTurn = null;
      }
      _safeNotify();
    }
  }

  Future<void> cancelResponse([ChatTurn? target]) async {
    final turn = target ?? _stoppableTurn;
    if (turn == null || !_canStopTurn(turn)) return;
    final active = _stoppableTurn?.turnId == turn.turnId;
    final generation = _responseGeneration;
    _stopping = true;
    _safeNotify();
    try {
      final result = await _api.cancelTurn(turn);
      if (active && generation != _responseGeneration) return;
      _upsertTurn(result);
      if (active && !result.isPending) {
        _responseGeneration += 1;
        _responding = false;
        _stoppableTurn = null;
      }
    } catch (_) {
      if (generation == _responseGeneration) _error = '未确认停止，请稍后重试';
    } finally {
      _stopping = false;
      _safeNotify();
    }
  }

  Future<void> _streamResponse(ChatTurn started, int generation) async {
    var reply = '';
    try {
      await for (final event in _api.streamChat(
        turnId: started.turnId,
        session: started.session,
        scope: started.scope,
        subjectId: started.subjectId,
        subjectTitle: started.subjectTitle,
        replyToTurnId: started.replyToTurnId,
        message: started.message,
      )) {
        if (generation != _responseGeneration) return;
        if (event.type == 'content' || event.type == 'delta') {
          final delta =
              (event.data['delta'] ?? event.data['text'])?.toString() ?? '';
          reply += delta;
          _upsertTurn(started.copyWith(reply: reply, status: 'pending'));
          _safeNotify();
        } else if (event.type == 'tool_call') {
          final name =
              (event.data['tool_name'] ?? event.data['name'])?.toString() ??
              '工具';
          if (reply.isEmpty || !reply.endsWith('\n')) {
            reply += '\n';
          }
          reply += '\n> 🔧 调用工具：`$name`\n';
          _upsertTurn(started.copyWith(reply: reply, status: 'pending'));
          _safeNotify();
        } else if (event.type == 'final') {
          reply = event.data['text']?.toString() ?? reply;
          _upsertTurn(started.copyWith(reply: reply, status: 'pending'));
          _safeNotify();
        } else if (event.type == 'approval_request') {
          await loadApprovals();
        } else if (event.type == 'error') {
          throw StateError(
            event.data['error']?.toString() ??
                event.data['message']?.toString() ??
                '对话执行失败',
          );
        } else if (event.type == 'cancelled') {
          _upsertTurn(started.copyWith(reply: '', status: 'cancelled'));
          _safeNotify();
          await _refreshTurn(started.turnId);
          return;
        } else if (event.type == 'done') {
          final finalReply = event.data['reply']?.toString() ?? reply;
          _upsertTurn(started.copyWith(reply: finalReply, status: 'done'));
          _safeNotify();
          await _refreshTurn(started.turnId);
          return;
        }
      }
      await _recoverResponse(started, generation);
    } catch (error) {
      if (generation != _responseGeneration) return;
      // The durable server turn may still be running after SSE disconnects.
      // Poll its authoritative state instead of falsely finishing or resending.
      try {
        await _recoverResponse(started, generation);
      } catch (_) {
        _error = _message(error, '连接中断，可稍后从对话记录查看执行结果');
        _safeNotify();
      }
    }
  }

  Future<void> _recoverResponse(ChatTurn started, int generation) async {
    for (var attempt = 0; attempt < 120; attempt++) {
      if (_disposed || generation != _responseGeneration) return;
      final current = await _api.fetchTurn(started.turnId);
      _upsertTurn(current);
      _safeNotify();
      if (current.isDone || current.hasError || current.status == 'cancelled') {
        return;
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    throw StateError('后台仍在处理，请稍后查看对话记录');
  }

  Future<bool> openPendingConfirmation(PendingConfirmation item) async {
    if (_busyConfirmationRefs.contains(item.ref)) return false;
    _busyConfirmationRefs.add(item.ref);
    _error = '';
    _safeNotify();
    try {
      final turn = await _api.openPendingConfirmation(
        item.ref,
        isCancelled: () => _disposed,
        onWaiting: () {
          _waitingConfirmationRefs.add(item.ref);
          _safeNotify();
        },
      );
      if (_disposed) return false;
      _upsertTurn(turn);
      // A pending hypothesis has no active reply target until Discuss is chosen.
      if (turn.isQuestion || (turn.isCard && turn.cardState == 'discussing')) {
        await selectDialogueContext(turn.turnId);
      }
      await loadPendingConfirmations(notify: false);
      return true;
    } catch (error) {
      _error = _message(error, '这条待聊内容暂时打不开');
      return false;
    } finally {
      _busyConfirmationRefs.remove(item.ref);
      _waitingConfirmationRefs.remove(item.ref);
      _safeNotify();
    }
  }

  Future<bool> selectDialogueContext(String turnId) async {
    try {
      final context = await _api.fetchContext(turnId);
      if (!context.valid) throw const FormatException('invalid context');
      _composeContext = const ChatComposeContext();
      _dialogueContext = context;
      _safeNotify();
      return true;
    } catch (error) {
      _error = _message(error, '无法进入这条对话上下文');
      _safeNotify();
      return false;
    }
  }

  Future<bool> actOnCard(ChatTurn turn, String action) async {
    if (_busyCardIds.contains(turn.turnId)) return false;
    _busyCardIds.add(turn.turnId);
    _error = '';
    _safeNotify();
    try {
      final response = await _api.actOnCard(turn.turnId, action);
      final outcome = response['outcome']?.toString() ?? '';
      if (outcome == 'processing' || response['state'] == 'processing') {
        await _pollCard(turn.turnId);
      } else {
        await _refreshTurn(turn.turnId);
      }
      if (action == 'discuss') {
        final rawPreview = response['context_preview'];
        if (rawPreview is Map) {
          final context = DialogueContext.fromJson(
            Map<String, dynamic>.from(rawPreview),
          );
          if (context.valid) _dialogueContext = context;
        }
        if (_dialogueContext == null) {
          await selectDialogueContext(turn.turnId);
        }
      } else if (_dialogueContext?.replyToTurnId == turn.turnId) {
        _dialogueContext = null;
      }
      await loadPendingConfirmations(notify: false);
      return true;
    } catch (error) {
      _error = _message(error, '猜测卡操作失败，请重试');
      return false;
    } finally {
      _busyCardIds.remove(turn.turnId);
      _safeNotify();
    }
  }

  Future<void> _pollCard(String turnId) async {
    const delays = [1, 2, 5, 5, 5, 5, 5];
    for (final delay in delays) {
      await Future<void>.delayed(Duration(seconds: delay));
      final turn = await _api.fetchTurn(turnId);
      _upsertTurn(turn);
      _safeNotify();
      if (turn.cardTerminal || turn.hasError) return;
    }
    throw TimeoutException('卡片仍在后台处理中');
  }

  Future<void> _refreshTurn(String turnId) async {
    try {
      _upsertTurn(await _api.fetchTurn(turnId));
    } catch (_) {
      await loadTurns(showLoading: false);
    }
  }

  ChatTurn? _turnById(String turnId) {
    for (final turn in _turns) {
      if (turn.turnId == turnId) return turn;
    }
    return null;
  }

  void _upsertTurn(ChatTurn turn) {
    final index = _turns.indexWhere((item) => item.turnId == turn.turnId);
    if (index < 0) {
      _turns.add(turn);
    } else {
      _turns[index] = turn;
    }
    _historySignature = _turnSignature(_turns);
  }

  String _turnSignature(List<ChatTurn> turns) {
    return turns
        .map(
          (turn) => [
            turn.turnId,
            turn.status,
            turn.updatedAt,
            turn.reply.length,
            turn.error,
            turn.cardState,
            turn.replyToTurnId,
          ].join('|'),
        )
        .join('\n');
  }

  String _newTurnId() {
    final random = _random.nextInt(1 << 32).toRadixString(36);
    return 'mobile-${DateTime.now().microsecondsSinceEpoch}-$random';
  }

  String _message(Object error, String fallback) {
    if (error is ApiException) return error.message;
    final text = error.toString().trim();
    return text.isEmpty ? fallback : text;
  }

  @override
  void dispose() {
    _disposed = true;
    _responseGeneration += 1; // Stop any in-flight response polling.
    stopHistorySync();
    super.dispose();
  }
}

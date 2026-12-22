import 'dart:convert';

import '../models/chat.dart';
import 'client.dart';

class ChatStreamEvent {
  const ChatStreamEvent({required this.type, required this.data});

  final String type;
  final Map<String, dynamic> data;
}

/// A bounded page of pending confirmations plus the full deduped backlog
/// count. `items` is capped by the backend; `total` is what the 对话 tab badge
/// should display, matching the desktop Web / extension clients.
class PendingConfirmationsPage {
  const PendingConfirmationsPage({required this.items, required this.total});

  final List<PendingConfirmation> items;
  final int total;
}

class ChatApi {
  final ApiClient _client;
  ChatApi(this._client);

  Future<ChatTurn> startTurn({
    String turnId = '',
    String session = 'popup',
    String scope = 'chat',
    String subjectId = '',
    String subjectTitle = '',
    String replyToTurnId = '',
    bool streaming = false,
    required String message,
  }) async {
    final data = await _client.post(
      '/chat/turns',
      body: {
        'turn_id': turnId,
        'session': session,
        'scope': scope,
        'subject_id': subjectId,
        'subject_title': subjectTitle,
        'reply_to_turn_id': replyToTurnId,
        'message': message,
        'streaming': streaming,
      },
      timeout: 35,
    );
    return ChatTurn.fromJson(data);
  }

  Stream<ChatStreamEvent> streamChat({
    required String turnId,
    required String message,
    String session = 'popup',
    String scope = 'chat',
    String subjectId = '',
    String subjectTitle = '',
    String replyToTurnId = '',
  }) async* {
    final body = {
      'turn_id': turnId,
      'session': session,
      'scope': scope,
      'subject_id': subjectId,
      'subject_title': subjectTitle,
      'reply_to_turn_id': replyToTurnId,
      'message': message,
    };
    for (final path in ['/chat/agent/stream', '/chat/stream']) {
      var received = false;
      try {
        String? event;
        await for (final line in _client.streamPostLines(path, body: body)) {
          final trimmed = line.trim();
          if (trimmed.startsWith('event:')) {
            event = trimmed.substring(6).trim();
          } else if (trimmed.startsWith('data:')) {
            final decoded = jsonDecode(trimmed.substring(5).trim());
            if (decoded is Map) {
              received = true;
              yield ChatStreamEvent(
                type: event ?? 'message',
                data: Map<String, dynamic>.from(decoded),
              );
            }
          }
        }
        return;
      } on ApiException catch (e) {
        // Only an unavailable agent endpoint may fall back. Never replay a
        // partially executed turn through a second engine.
        if (path == '/chat/agent/stream' &&
            !received &&
            [404, 503].contains(e.statusCode)) {
          continue;
        }
        rethrow;
      }
    }
  }

  Future<List<Map<String, dynamic>>> fetchApprovals() async {
    final result = await _client.get('/chat/approvals?limit=50');
    if (result['items'] is! List) throw const FormatException('审批列表响应不完整');
    return (result['items'] as List)
        .whereType<Map>()
        .map((r) => Map<String, dynamic>.from(r))
        .toList();
  }

  Future<Map<String, dynamic>> decideApproval(
    String id, {
    required bool approve,
    String reason = '',
  }) => _client.post(
    '/chat/approvals/${Uri.encodeComponent(id)}/${approve ? 'approve' : 'reject'}',
    body: approve ? {} : {'reason': reason},
    timeout: 30,
  );

  Future<ChatTurn> cancelTurn(ChatTurn turn) async {
    final data = await _client.post(
      '/chat/turns/${Uri.encodeComponent(turn.turnId)}/cancel',
      body: {'session': turn.session, 'session_id': turn.sessionId},
      timeout: 10,
    );
    return ChatTurn.fromJson(data);
  }

  Future<ChatTurn> fetchTurn(String turnId) async {
    final data = await _client.get(
      '/chat/turns/${Uri.encodeComponent(turnId)}',
      timeout: 10,
    );
    return ChatTurn.fromJson(data);
  }

  Future<List<ChatTurn>> fetchTurns({
    String session = 'popup',
    String scope = '',
    int limit = 100,
  }) async {
    final query = <String, String>{
      'session': session,
      'limit': limit.toString(),
      if (scope.isNotEmpty) 'scope': scope,
    };
    final suffix = Uri(queryParameters: query).query;
    final data = await _client.get('/chat/turns?$suffix', timeout: 12);
    final rawItems = data['items'];
    if (rawItems is! List) return const [];
    return rawItems
        .whereType<Map>()
        .map((item) => ChatTurn.fromJson(Map<String, dynamic>.from(item)))
        .toList();
  }

  Future<PendingConfirmationsPage> fetchPendingConfirmations() async {
    final data = await _client.get(
      '/chat/pending-confirmations?session=popup',
      timeout: 10,
    );
    final rawItems = data['items'];
    final items = rawItems is List
        ? rawItems
              .whereType<Map>()
              .map(
                (item) => PendingConfirmation.fromJson(
                  Map<String, dynamic>.from(item),
                ),
              )
              .toList()
        : <PendingConfirmation>[];
    // Older backends may omit `total`; fall back to the page count.
    final rawTotal = data['total'] ?? data['count'];
    final total = rawTotal is num ? rawTotal.toInt() : items.length;
    return PendingConfirmationsPage(items: items, total: total < 0 ? 0 : total);
  }

  Future<ChatTurn> openPendingConfirmation(
    String ref, {
    void Function()? onWaiting,
    bool Function()? isCancelled,
    Duration busyRetryWindow = const Duration(minutes: 2),
  }) async {
    final elapsed = Stopwatch()..start();
    const delays = [1, 2, 3, 5];
    var attempt = 0;
    while (true) {
      if (isCancelled?.call() ?? false) {
        throw StateError('已取消打开待聊内容');
      }
      try {
        final data = await _client.post(
          '/chat/pending-confirmations/${Uri.encodeComponent(ref)}/open',
          body: const {'session': 'popup'},
          timeout: 60,
        );
        return ChatTurn.fromJson(data);
      } on ApiException catch (error) {
        // This explicit admission failure guarantees the open was not applied.
        // Never replay a request after an ambiguous transport or server failure.
        if (!_isDialogueBusy(error)) rethrow;
        if (elapsed.elapsed >= busyRetryWindow) {
          throw ApiException(
            503,
            jsonEncode({
              'detail': {
                'code': 'dialogue_busy_timeout',
                'message': '后台整理仍未完成，请稍后再点击打开。',
              },
            }),
          );
        }
        onWaiting?.call();
        await Future<void>.delayed(
          Duration(seconds: delays[attempt.clamp(0, delays.length - 1)]),
        );
        attempt++;
      }
    }
  }

  bool _isDialogueBusy(ApiException error) {
    if (error.statusCode != 503) return false;
    try {
      final body = jsonDecode(error.body);
      return body is Map &&
          body['detail'] is Map &&
          body['detail']['code'] == 'dialogue_busy';
    } on FormatException {
      return false;
    }
  }

  Future<Map<String, dynamic>> actOnCard(String turnId, String action) {
    return _client.post(
      '/chat/cards/${Uri.encodeComponent(turnId)}/action',
      body: {'action': action},
      timeout: 65,
    );
  }

  Future<DialogueContext> fetchContext(String turnId) async {
    final data = await _client.get(
      '/chat/contexts/${Uri.encodeComponent(turnId)}',
      timeout: 10,
    );
    return DialogueContext.fromJson(data);
  }
}

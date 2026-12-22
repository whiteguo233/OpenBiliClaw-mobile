import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:openbiliclaw_app/api/client.dart';
import 'package:openbiliclaw_app/providers/chat_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'ordinary chat stop targets its durable turn and waits for confirmation',
    () async {
      final streamStarted = Completer<void>();
      final cancelCalled = Completer<void>();
      final cancelAccepted = Completer<void>();
      var id = '';
      var cancels = 0;
      Map<String, Object> turn(String status) => {
        'turn_id': id,
        'session': 'popup',
        'session_id': 'default',
        'scope': 'chat',
        'message': 'test',
        'status': status,
      };
      final provider = ChatProvider(
        _StreamingClient(
          streamStarted: streamStarted,
          cancelAccepted: cancelAccepted,
          directClientFactory: () => MockClient((request) async {
            final path = request.url.path;
            if (path.endsWith('/chat/turns') && request.method == 'POST') {
              id = (jsonDecode(request.body) as Map)['turn_id'] as String;
              return http.Response(jsonEncode(turn('pending')), 200);
            }
            if (path.endsWith('/chat/turns/$id/cancel')) {
              cancels++;
              expect(jsonDecode(request.body), {
                'session': 'popup',
                'session_id': 'default',
              });
              cancelCalled.complete();
              await cancelAccepted.future;
              return http.Response(jsonEncode(turn('cancelled')), 200);
            }
            if (path.endsWith('/chat/turns/$id')) {
              return http.Response(jsonEncode(turn('cancelled')), 200);
            }
            return http.Response('{"items":[],"total":0}', 200);
          }),
        ),
      );
      addTearDown(provider.dispose);
      final send = provider.sendMessage('test');
      await streamStarted.future.timeout(const Duration(seconds: 6));
      expect(provider.canStopResponse, true);
      final stop = provider.cancelResponse();
      await cancelCalled.future.timeout(const Duration(seconds: 6));
      expect(provider.responding, true);
      expect(provider.canStopResponse, false);
      await provider.cancelResponse();
      cancelAccepted.complete();
      await Future.wait([stop, send]);
      expect(cancels, 1);
      expect(provider.responding, false);
      expect(provider.turns.single.status, 'cancelled');
    },
  );
}

class _StreamingClient extends ApiClient {
  _StreamingClient({
    required this.streamStarted,
    required this.cancelAccepted,
    required super.directClientFactory,
  });

  final Completer<void> streamStarted;
  final Completer<void> cancelAccepted;

  @override
  Stream<String> streamPostLines(
    String path, {
    Map<String, dynamic>? body,
  }) async* {
    expect(path, '/chat/agent/stream');
    streamStarted.complete();
    await cancelAccepted.future;
    yield 'event: cancelled';
    yield 'data: {"status":"cancelled"}';
  }
}

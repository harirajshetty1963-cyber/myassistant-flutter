// The session: restored at launch, renewed, ended by the server, and gone for
// good after signing out, whatever arrives late (2026-12-25).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myassistant/services/api_service.dart';
import 'package:myassistant/services/auth_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final auth = AuthService.instance;
  late Map<String, String> store;
  late bool storageFails;
  var cleaned = 0;
  auth.onSignOut(() async => cleaned++);

  Map<String, dynamic> person(int id, String name) => {'id': id, 'name': name, 'provider': 'email'};
  http.Response ok(Map<String, dynamic> j) => http.Response(jsonEncode(j), 200);

  /// Runs [body] with [answer] as the server.
  Future<void> server(FutureOr<http.Response> Function(http.Request) answer, Future<void> Function() body) =>
      http.runWithClient(body, () => MockClient((r) async => answer(r)));

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store = {};
    storageFails = false;
    cleaned = 0;
    auth.user = null;
    auth.sessionEnded = false;
    ApiService.sessionToken = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (c) async {
      if (storageFails) throw PlatformException(code: 'keystore');
      final a = (c.arguments as Map?) ?? {};
      final k = a['key'] as String?;
      switch (c.method) {
        case 'read':
          return store[k];
        case 'write':
          store[k!] = a['value'] as String;
        case 'delete':
          store.remove(k);
      }
      return null;
    });
  });

  void remembered(int id, String name) {
    store['session_token'] = 'T$id';
    store['auth_user_json_v1'] = jsonEncode(person(id, name));
  }

  test('with nothing stored the app opens signed out', () async {
    await server((_) => fail('no call is needed'), auth.init);
    expect(auth.isSignedIn, isFalse);
    expect(auth.restored, isTrue);
  });

  test('a remembered person is in at once, before the server answers', () async {
    remembered(1, 'Asha');
    final reply = Completer<http.Response>();
    await server((_) => reply.future, () async {
      await auth.init();
      expect(auth.user!.name, 'Asha');
      reply.complete(ok({'user': person(1, 'Asha Rao'), 'token': 'T1-new'}));
      await pumpEventQueue();
    });
    expect(auth.user!.name, 'Asha Rao');
    expect(ApiService.sessionToken, 'T1-new', reason: 'the renewed token is used');
    expect(store['session_token'], 'T1-new', reason: 'and kept');
  });

  test('what runs at sign-in knows who it is, at a launch too', () async {
    final seen = <int?>[];
    auth.onSignIn(() async => seen.add(auth.user?.id));
    remembered(5, 'Asha');
    await server((_) => ok({'user': person(5, 'Asha')}), () async {
      await auth.init();
      await pumpEventQueue();
    });
    expect(seen, [5]);
  });

  test('a revoked session signs out, says why and clears the phone', () async {
    remembered(1, 'Asha');
    await server((_) => http.Response('{"error":"expired"}', 401), () async {
      await auth.init();
      await pumpEventQueue();
    });
    expect(auth.isSignedIn, isFalse);
    expect(auth.sessionEnded, isTrue);
    expect(store, isEmpty);
    expect(cleaned, 1);
  });

  test('no signal, or a server fault, keeps the person signed in', () async {
    for (final bad in <FutureOr<http.Response> Function(http.Request)>[
      (_) => throw http.ClientException('offline'),
      (_) => http.Response('oops', 503),
    ]) {
      remembered(1, 'Asha');
      await server(bad, () async {
        await auth.init();
        await pumpEventQueue();
      });
      expect(auth.user!.name, 'Asha');
      expect(ApiService.sessionToken, 'T1');
    }
  });

  test('signing out while the launch check is failing stays signed out', () async {
    remembered(1, 'Asha');
    final reply = Completer<http.Response>();
    await server((_) => reply.future, () async {
      await auth.init();
      await auth.signOut();
      reply.completeError(http.ClientException('timed out'));
      await pumpEventQueue();
    });
    expect(auth.isSignedIn, isFalse);
  });

  test('a late refresh never brings the previous account back', () async {
    auth.user = AppUser.fromJson(person(1, 'Asha'));
    ApiService.sessionToken = 'T1';
    final reply = Completer<http.Response>();
    await server((_) => reply.future, () async {
      final refresh = auth.refreshUser();
      await auth.signOut();
      reply.complete(ok({'user': person(1, 'Asha')}));
      await refresh;
    });
    expect(auth.isSignedIn, isFalse);
    expect(store, isEmpty);
  });

  test('signing out cleans up even when secure storage fails', () async {
    auth.user = AppUser.fromJson(person(1, 'Asha'));
    ApiService.sessionToken = 'T1';
    storageFails = true;
    var told = 0;
    void listen() => told++;
    auth.addListener(listen);
    await auth.signOut();
    auth.removeListener(listen);
    expect(auth.isSignedIn, isFalse);
    expect(cleaned, 1, reason: "the last person's data is dropped");
    expect(told, greaterThan(0), reason: 'the sign-in screen appears');
  });

  test('signing in works for this visit when secure storage fails', () async {
    storageFails = true;
    await server((_) => ok({'token': 'T2', 'user': person(2, 'Ravi')}),
        () => auth.logIn(email: 'r@example.test', password: 'x'));
    expect(auth.user!.name, 'Ravi');
    expect(ApiService.sessionToken, 'T2');
  });

  test('a refusal is said in the server\'s words, and nobody is signed in', () async {
    await server((_) => http.Response('{"error":"wrong email or password"}', 401), () async {
      await expectLater(auth.logIn(email: 'r@example.test', password: 'x'),
          throwsA(isA<AuthException>().having((e) => e.message, 'message', 'Wrong email or password')));
    });
    expect(auth.isSignedIn, isFalse);
  });

  test('a service that never finishes cleaning up does not stop the sign-out', () async {
    var stuck = true;
    auth.onSignOut(() => stuck ? Completer<void>().future : Future.value());
    var after = false;
    auth.onSignOut(() async => after = true);
    ApiService.sessionToken = 'T1';
    auth.user = AppUser.fromJson(person(1, 'Asha'));
    await server((_) => ok({'ok': true}), auth.signOut);
    stuck = false;
    expect(auth.isSignedIn, isFalse);
    expect(after, isTrue, reason: 'the rest is still cleaned up');
  });
}

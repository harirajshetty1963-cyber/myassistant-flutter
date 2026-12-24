// Stands in for the server in screen tests: answers from
// test/fixtures/screens.json, which the backend's scripts/app-fixtures.js
// writes from the real routes.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

class ScreensServer extends HttpOverrides {
  ScreensServer(String file) {
    final all = jsonDecode(File(file).readAsStringSync()) as Map<String, dynamic>;
    final by = (all['answers'] as Map).cast<String, dynamic>();
    _madeAt = all['madeAt'] as int;
    _answers = by.map((k, v) => MapEntry(k, (v as Map).cast<String, dynamic>()));
  }

  late final int _madeAt;
  late final Map<String, Map<String, dynamic>> _answers;

  /// Whose answers to give; empty means the server cannot answer.
  String persona = '';

  /// Addresses asked for that the file has no answer to.
  final missing = <String>{};

  /// The answers were written on one day: times move along to today.
  dynamic _today(dynamic v) {
    if (v is Map) return v.map((k, x) => MapEntry(k as String, _today(x)));
    if (v is List) return v.map(_today).toList();
    if (v is int && (v - _madeAt).abs() < 400 * 86400000) {
      return v + DateTime.now().millisecondsSinceEpoch - _madeAt;
    }
    return v;
  }

  (int, String) answer(String method, Uri u) {
    final mine = _answers[persona];
    if (mine == null || method != 'GET') return (400, '{"error":"not in a test"}');
    final path = u.path.replaceFirst(RegExp(r'^/api(?=/)'), '');
    final hit = mine[path] ?? mine[path.replaceFirst(RegExp(r'/\d+$'), '/1')];
    if (hit == null) {
      missing.add(path);
      return (404, '{"error":"not found"}');
    }
    return (200, jsonEncode(_today(hit)));
  }

  @override
  HttpClient createHttpClient(SecurityContext? context) => _Client(this);
}

class _Client implements HttpClient {
  _Client(this.server);
  final ScreensServer server;
  @override
  bool autoUncompress = true;
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async => _Request(server, method, url);
  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);
  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

class _Request implements HttpClientRequest {
  _Request(this.server, this.method, this.uri);
  final ScreensServer server;
  @override
  final String method;
  @override
  final Uri uri;
  @override
  final HttpHeaders headers = _Headers();
  @override
  Future<void> addStream(Stream<List<int>> stream) => stream.drain<void>();
  @override
  Future<HttpClientResponse> close() async {
    final (code, body) = server.answer(method, uri);
    return _Response(code, utf8.encode(body));
  }

  @override
  Future<HttpClientResponse> get done => Completer<HttpClientResponse>().future;
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

class _Headers implements HttpHeaders {
  @override
  void forEach(void Function(String name, List<String> values) action) =>
      action('content-type', ['application/json; charset=utf-8']);
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response(this.statusCode, this._body);
  @override
  final int statusCode;
  final List<int> _body;
  @override
  int get contentLength => _body.length;
  @override
  HttpHeaders get headers => _Headers();
  @override
  bool get isRedirect => false;
  @override
  bool get persistentConnection => false;
  @override
  String get reasonPhrase => '';
  @override
  List<RedirectInfo> get redirects => const [];
  @override
  HttpClientResponseCompressionState get compressionState => HttpClientResponseCompressionState.notCompressed;
  @override
  StreamSubscription<List<int>> listen(void Function(List<int>)? onData,
          {Function? onError, void Function()? onDone, bool? cancelOnError}) =>
      Stream<List<int>>.value(_body).listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

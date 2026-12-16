import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'plan.dart';

export 'plan.dart';

enum ServerLinkState { disabled, connecting, connected, unreachable }

/// Liaison avec le serveur domotique (server/warm.py sur le Raspberry Pi) :
/// c'est lui qui tient le programme hebdomadaire et les absences, et envoie
/// les commandes aux radiateurs au bon moment (ils n'ont pas d'horloge).
/// L'appli suit son flux temps réel (`/api/events`) et modifie les réglages
/// par son API, comme le tableau de bord web.
class ServerService extends ChangeNotifier {
  ServerService({HttpClient? client}) : _http = client ?? HttpClient() {
    _http.connectionTimeout = const Duration(seconds: 5);
  }

  static const _retryDelay = Duration(seconds: 10);
  // Le serveur envoie un commentaire toutes les 20 s : au-delà, liaison perdue
  static const _silenceTimeout = Duration(seconds: 50);
  static const _requestTimeout = Duration(seconds: 10);

  final HttpClient _http;

  /// Adresse du serveur (ex. `http://10.11.0.6:8080`) ; vide : désactivé.
  String url = '';
  ServerLinkState state = ServerLinkState.disabled;
  String lastError = '';

  /// Réglages (null tant qu'ils ne sont pas reçus).
  PlanConfig? plan;

  /// Radiateurs connus du serveur, par topic (`source`).
  final Map<String, ServerDevice> devices = {};

  HttpClientRequest? _request;
  StreamSubscription<String>? _lines;
  Timer? _retry;
  Timer? _silence;
  int _generation = 0;
  bool _disposed = false;

  bool get isConnected => state == ServerLinkState.connected;

  /// Programme et absence utilisables (flux reçu).
  bool get isReady => isConnected && plan != null;

  /// Radiateurs du serveur triés par nom.
  List<ServerDevice> get sortedDevices => devices.values.toList()
    ..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));

  /// Noms des radiateurs encore à rétablir après une absence et injoignables
  /// (les autres le sont aussitôt).
  List<String> get waitingRestores => [
    for (final s in plan?.restores ?? const <String>[])
      if (devices[s]?.online == false) devices[s]!.label,
  ];

  /// Adresse normalisée (`http://` ajouté, sans `/` final) ; vide si
  /// invalide.
  static String normalize(String text) {
    var t = text.trim();
    if (t.isEmpty) return '';
    if (!t.contains('://')) t = 'http://$t';
    while (t.endsWith('/')) {
      t = t.substring(0, t.length - 1);
    }
    final uri = Uri.tryParse(t);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      return '';
    }
    return t;
  }

  /// Applique [value] et (re)connecte le flux.
  void configure(String value) {
    url = normalize(value);
    _close();
    plan = null;
    devices.clear();
    if (url.isEmpty) {
      _setState(ServerLinkState.disabled);
      return;
    }
    _connect();
  }

  /// Reconnexion immédiate si la liaison est perdue (retour au premier plan).
  void reconnectIfNeeded() {
    if (url.isNotEmpty && state == ServerLinkState.unreachable) {
      _close();
      _connect();
    }
  }

  Future<void> _connect() async {
    final generation = ++_generation;
    // Pendant les nouvelles tentatives, reste « injoignable » (pas de clignotement)
    if (state != ServerLinkState.unreachable) {
      _setState(ServerLinkState.connecting);
    }
    try {
      final request = await _http.getUrl(Uri.parse('$url/api/events'));
      if (generation != _generation) {
        request.abort();
        return;
      }
      _request = request;
      request.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
      final response = await request.close();
      if (generation != _generation) return;
      if (response.statusCode != 200) {
        throw HttpException('réponse ${response.statusCode}');
      }
      _armSilence(generation);
      var event = '';
      final data = StringBuffer();
      _lines = response
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            (line) {
              if (generation != _generation) return;
              _armSilence(generation);
              if (line.isEmpty) {
                if (data.isNotEmpty) _onEvent(event, data.toString());
                event = '';
                data.clear();
              } else if (line.startsWith('event:')) {
                event = line.substring(6).trim();
              } else if (line.startsWith('data:')) {
                if (data.isNotEmpty) data.write('\n');
                data.write(line.substring(5).trimLeft());
              }
            },
            onError: (Object e) => _lost(generation, e),
            onDone: () => _lost(generation, 'liaison fermée par le serveur'),
            cancelOnError: true,
          );
    } catch (e) {
      _lost(generation, e);
    }
  }

  void _onEvent(String event, String text) {
    try {
      final data = jsonDecode(text);
      if (event == 'devices') {
        devices
          ..clear()
          ..addEntries([
            for (final d in data as List)
              MapEntry(
                (d as Map<String, dynamic>)['source'] as String,
                ServerDevice(d),
              ),
          ]);
      } else if (event == 'plan') {
        plan = PlanConfig.fromJson(data as Map<String, dynamic>);
      } else {
        final device = ServerDevice(data as Map<String, dynamic>);
        devices[device.source] = device;
      }
    } catch (_) {
      return; // événement invalide : ignoré
    }
    lastError = '';
    if (state != ServerLinkState.connected) {
      state = ServerLinkState.connected;
    }
    if (!_disposed) notifyListeners();
  }

  void _armSilence(int generation) {
    _silence?.cancel();
    _silence = Timer(
      _silenceTimeout,
      () => _lost(generation, 'plus de nouvelles du serveur'),
    );
  }

  void _lost(int generation, Object error) {
    if (generation != _generation || _disposed) return;
    lastError = error is SocketException
        ? (error.osError?.message ?? error.message)
        : error.toString();
    _close();
    _setState(ServerLinkState.unreachable);
    _retry = Timer(_retryDelay, _connect);
  }

  void _close() {
    _generation++;
    _retry?.cancel();
    _retry = null;
    _silence?.cancel();
    _silence = null;
    _lines?.cancel();
    _lines = null;
    _request?.abort();
    _request = null;
  }

  void _setState(ServerLinkState s) {
    if (_disposed) return;
    state = s;
    notifyListeners();
  }

  // ── API ───────────────────────────────────────────────────────────────

  /// Envoie [body] en JSON et renvoie les réglages à jour, aussitôt pris en
  /// compte ; [ServerException] avec le message du serveur en cas de refus.
  Future<PlanConfig> _post(String path, Map<String, dynamic> body) async {
    if (url.isEmpty) throw const ServerException('serveur non configuré');
    final Map<String, dynamic> reply;
    try {
      final request = await _http.postUrl(Uri.parse('$url$path'));
      // Longueur annoncée : le serveur ne lit pas les envois par morceaux
      final bytes = utf8.encode(jsonEncode(body));
      request.headers.contentType = ContentType.json;
      request.contentLength = bytes.length;
      request.add(bytes);
      final response = await request.close().timeout(_requestTimeout);
      final text = await response
          .transform(utf8.decoder)
          .join()
          .timeout(_requestTimeout);
      reply = jsonDecode(text) as Map<String, dynamic>;
      if (response.statusCode != 200) {
        throw ServerException(
          reply['error'] as String? ?? 'refus (${response.statusCode})',
        );
      }
    } on ServerException {
      rethrow;
    } on TimeoutException {
      throw const ServerException('le serveur ne répond pas');
    } on SocketException catch (e) {
      throw ServerException(
        'serveur injoignable (${e.osError?.message ?? e.message})',
      );
    } on FormatException {
      throw const ServerException('réponse invalide du serveur');
    }
    final config = PlanConfig.fromJson(reply);
    plan = config;
    if (!_disposed) notifyListeners();
    return config;
  }

  /// Enregistre les programmes {topic: programme}, appliqués aussitôt.
  Future<PlanConfig> setSchedules(Map<String, Schedule> schedules) => _post(
    '/api/schedule',
    {
      'schedules': {for (final e in schedules.entries) e.key: e.value.toJson()},
    },
  );

  /// Fin de la dérogation : retour au mode du programme.
  Future<PlanConfig> resume(String source) =>
      _post('/api/schedule/resume', {'source': source});

  /// Absence : `set`, `edit`, `back`, `cancel` ou `forget` (cf. README du
  /// serveur).
  Future<PlanConfig> vacation(Map<String, dynamic> body) =>
      _post('/api/vacation', body);

  @override
  void dispose() {
    _disposed = true;
    _close();
    _http.close(force: true);
    super.dispose();
  }
}

class ServerException implements Exception {
  const ServerException(this.message);
  final String message;

  @override
  String toString() => message;
}

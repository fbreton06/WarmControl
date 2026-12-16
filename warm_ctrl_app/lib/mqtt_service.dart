import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';

enum MqttLinkState { disabled, disconnected, connecting, connected }

/// Broker MQTT par lequel l'appli joint les radiateurs.
class MqttSettings {
  const MqttSettings({
    this.host = '',
    this.port = 1883,
    this.user = '',
    this.password = '',
  });

  final String host;
  final int port;
  final String user;
  final String password;

  /// Sans broker, la liaison MQTT est désactivée.
  bool get isComplete => host.isNotEmpty;

  factory MqttSettings.fromJson(Map<String, dynamic> m) => MqttSettings(
    host: m['host'] as String? ?? '',
    port: m['port'] as int? ?? 1883,
    user: m['user'] as String? ?? '',
    password: m['password'] as String? ?? '',
  );

  Map<String, dynamic> toJson() => {
    'host': host,
    'port': port,
    'user': user,
    'password': password,
  };
}

/// Topic de publication refusé par le firmware : celui de l'appli, celui du
/// serveur (ou en dessous), ou avec un joker.
bool isReservedTopic(String topic) =>
    topic.contains('+') ||
    topic.contains('#') ||
    [
      MqttService.appTopic,
      MqttService.serverTopic,
    ].any((t) => topic == t || topic.startsWith('$t/'));

/// Liaison MQTT avec les radiateurs (cf. esp32/WarmCtrl/MQTT.md). Chaque
/// module a son topic (son « topic de publication », ex. `warm/salon`) et
/// reçoit les commandes sous `<topic>/<commande>`, avec `source` : le topic de
/// l'expéditeur, ici toujours [appTopic], et `id`. Il répond sous
/// `warm/app/<commande>` en renvoyant cet `id` (chaque appli y reconnaît ses
/// réponses) et y publie aussi ses événements non sollicités
/// (`warm/app/<nom>`, ex. `warm/app/salon`), son propre topic dans `source`
/// et le type dans `action`.
class MqttService extends ChangeNotifier {
  static const appTopic = 'warm/app';
  static const serverTopic = 'warm/server';
  static const _retryDelay = Duration(seconds: 15);

  MqttSettings settings = const MqttSettings();
  MqttLinkState state = MqttLinkState.disabled;
  String lastError = '';

  /// Message d'un module : son topic ([source]), l'action (commande à
  /// laquelle il répond, ou événement) et le JSON reçu.
  void Function(String source, String action, Map<String, dynamic> data)?
  onMessage;

  MqttServerClient? _client;
  StreamSubscription? _updates;
  Timer? _retry;
  bool _disposed = false;

  bool get isConnected => state == MqttLinkState.connected;

  // Préfixe des `id` de commande : plusieurs applis partagent warm/app, chacune
  // reconnaît ses réponses à leur `id`, que le module renvoie tel quel
  final String _instance = Random().nextInt(1 << 32).toRadixString(16);
  int _sequence = 0;

  /// Réponse à une commande envoyée par cette instance (et non par une autre
  /// appli abonnée à warm/app).
  bool isOwnReply(Map<String, dynamic> data) =>
      (data['id'] as String? ?? '').startsWith('$_instance-');

  /// Applique [value] et (re)connecte au broker si la configuration est
  /// complète.
  Future<void> configure(MqttSettings value) async {
    settings = value;
    await _close();
    if (!settings.isComplete) {
      _setState(MqttLinkState.disabled);
      return;
    }
    _setState(MqttLinkState.disconnected);
    await _connect();
  }

  Future<void> _connect() async {
    if (_disposed || !settings.isComplete) return;
    _setState(MqttLinkState.connecting);
    // Identifiant propre à cette instance : deux téléphones ne s'éjectent pas
    final id = 'warm_ctrl_app_${Random().nextInt(1 << 32).toRadixString(16)}';
    final client = MqttServerClient.withPort(settings.host, id, settings.port)
      ..keepAlivePeriod = 30
      ..connectTimeoutPeriod = 5000
      ..autoReconnect = true
      ..resubscribeOnAutoReconnect = true
      ..logging(on: false);
    client.connectionMessage = MqttConnectMessage()
        .withClientIdentifier(id)
        .startClean();
    // Connecté une fois abonné à warm/app/# : les réponses aux pings, envoyés
    // dès cet état, ne sont pas perdues
    client.onSubscribed = (_) {
      if (_client == client) _setState(MqttLinkState.connected);
    };
    client.onAutoReconnect = () => _setState(MqttLinkState.connecting);
    client.onDisconnected = () {
      if (_client == client) _setState(MqttLinkState.disconnected);
    };
    _client = client;
    try {
      await client.connect(
        settings.user.isEmpty ? null : settings.user,
        settings.password.isEmpty ? null : settings.password,
      );
    } catch (e) {
      lastError = e.toString();
    }
    if (_client != client) return; // reconfiguré entre-temps
    if (client.connectionStatus?.state != MqttConnectionState.connected) {
      if (lastError.isEmpty) {
        lastError =
            'connexion refusée (${client.connectionStatus?.returnCode})';
      }
      client.disconnect();
      _client = null;
      _setState(MqttLinkState.disconnected);
      // La reconnexion automatique ne vaut qu'après une première connexion
      _retry = Timer(_retryDelay, _connect);
      return;
    }
    lastError = '';
    _updates = client.updates?.listen(_onMessages);
    client.subscribe('$appTopic/#', MqttQos.atMostOnce);
  }

  void _onMessages(List<MqttReceivedMessage<MqttMessage?>> messages) {
    for (final m in messages) {
      final payload = m.payload;
      if (payload is! MqttPublishMessage) continue;
      try {
        final data =
            jsonDecode(utf8.decode(payload.payload.message))
                as Map<String, dynamic>;
        final source = data['source'] as String? ?? '';
        final action = data['action'] as String? ?? m.topic.split('/').last;
        if (source.isNotEmpty) onMessage?.call(source, action, data);
      } catch (_) {
        // message invalide : ignoré
      }
    }
  }

  /// Envoie [command] (mêmes JSON qu'en Bluetooth) au module de topic
  /// [topic], sous `<topic>/<commande>`, avec un `id` propre à cette
  /// instance. Sa réponse arrive par [onMessage] (cf. [isOwnReply]).
  void sendCommand(String topic, Map<String, dynamic> command) {
    final client = _client;
    if (client == null || !isConnected) {
      throw const MqttServiceException('broker MQTT non connecté');
    }
    final builder = MqttClientPayloadBuilder()
      ..addUTF8String(
        jsonEncode({
          ...command,
          'source': appTopic,
          'id': '$_instance-${_sequence++}',
        }),
      );
    client.publishMessage(
      '$topic/${command['command']}',
      MqttQos.atMostOnce,
      builder.payload!,
    );
  }

  Future<void> _close() async {
    _retry?.cancel();
    _retry = null;
    await _updates?.cancel();
    _updates = null;
    final client = _client;
    _client = null;
    client?.autoReconnect = false;
    client?.disconnect();
  }

  void _setState(MqttLinkState s) {
    if (_disposed) return;
    state = s;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _close();
    super.dispose();
  }
}

class MqttServiceException implements Exception {
  const MqttServiceException(this.message);
  final String message;

  @override
  String toString() => message;
}

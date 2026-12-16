import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

enum BleLinkState { disconnected, connecting, connected }

/// Liaison Bluetooth LE avec le radiateur WarmCtrl. UUID partagés avec
/// esp32/WarmCtrl/globals.h.
///   - CONFIG  (read/write) : config réseau/système en JSON
///   - STATE   (notify)     : état du radiateur en JSON
///   - COMMAND (write)      : commande JSON (mêmes messages que MQTT)
///   - STATUS  (notify)     : {"ok": bool, "message": "..."} après CONFIG / COMMAND
///   - OTA     (write)      : morceaux de l'image firmware
///
/// La connexion est maintenue : si le module redémarre ou s'éloigne, on
/// retente toutes les [_retryDelay] tant que [start] est actif.
class BleService {
  static final Guid serviceUuid = Guid('6e1d1001-8b4f-4c1a-9a3e-b3d1c0ffee02');
  static final Guid configUuid = Guid('6e1d1002-8b4f-4c1a-9a3e-b3d1c0ffee02');
  static final Guid stateUuid = Guid('6e1d1003-8b4f-4c1a-9a3e-b3d1c0ffee02');
  static final Guid commandUuid = Guid('6e1d1004-8b4f-4c1a-9a3e-b3d1c0ffee02');
  static final Guid statusUuid = Guid('6e1d1005-8b4f-4c1a-9a3e-b3d1c0ffee02');
  static final Guid otaUuid = Guid('6e1d1006-8b4f-4c1a-9a3e-b3d1c0ffee02');

  static const _retryDelay = Duration(seconds: 3);
  static const _statusTimeout = Duration(seconds: 5);
  // ota_end : le module vérifie l'image (MD5) avant de répondre
  static const _otaEndTimeout = Duration(seconds: 20);

  BleService(this.device);

  final BluetoothDevice device;
  BluetoothCharacteristic? _config;
  BluetoothCharacteristic? _state;
  BluetoothCharacteristic? _command;
  BluetoothCharacteristic? _status;
  BluetoothCharacteristic? _ota;

  BleLinkState state = BleLinkState.disconnected;
  String lastError = '';
  Function(BleLinkState)? onStateChanged;

  /// État du radiateur reçu par notification STATE.
  Function(Map<String, dynamic>)? onRadiatorState;

  bool _wanted = false; // connexion souhaitée (start) ou non (stop)
  bool _otaRunning = false;
  Timer? _retry;
  StreamSubscription<BluetoothConnectionState>? _connSub;
  StreamSubscription<List<int>>? _stateSub;

  // ── Scan des modules ───────────────────────────────────────────────────
  static Stream<List<ScanResult>> get scanResults =>
      FlutterBluePlus.scanResults;
  static Stream<bool> get isScanning => FlutterBluePlus.isScanning;

  static Future<void> startScan() async {
    if (!await FlutterBluePlus.isSupported) {
      throw const BleException('Bluetooth LE non supporté');
    }
    if (FlutterBluePlus.adapterStateNow != BluetoothAdapterState.on) {
      await FlutterBluePlus.turnOn(); // Android : demande d'activation
    }
    await FlutterBluePlus.startScan(
      withServices: [serviceUuid],
      timeout: const Duration(seconds: 10),
    );
  }

  static Future<void> stopScan() => FlutterBluePlus.stopScan();

  // ── Connexion maintenue ────────────────────────────────────────────────
  void start() {
    _wanted = true;
    _connSub ??= device.connectionState.listen((s) {
      if (s == BluetoothConnectionState.disconnected &&
          state == BleLinkState.connected) {
        _clearCharacteristics();
        _setState(BleLinkState.disconnected);
        _scheduleRetry();
      }
    });
    _tryConnect();
  }

  Future<void> stop() async {
    _wanted = false;
    _retry?.cancel();
    await _connSub?.cancel();
    _connSub = null;
    _clearCharacteristics();
    await device.disconnect();
    _setState(BleLinkState.disconnected);
  }

  Future<void> _tryConnect() async {
    if (!_wanted || state != BleLinkState.disconnected) return;
    _setState(BleLinkState.connecting);
    try {
      await device.connect(timeout: const Duration(seconds: 10)); // MTU 512
      final services = await device.discoverServices();
      for (final s in services.where((s) => s.uuid == serviceUuid)) {
        for (final c in s.characteristics) {
          if (c.uuid == configUuid) _config = c;
          if (c.uuid == stateUuid) _state = c;
          if (c.uuid == commandUuid) _command = c;
          if (c.uuid == statusUuid) _status = c;
          if (c.uuid == otaUuid) _ota = c;
        }
      }
      if ([_config, _state, _command, _status, _ota].contains(null)) {
        throw const BleException('service WarmCtrl introuvable (firmware ?)');
      }
      _stateSub = _state!.onValueReceived.listen(_onState);
      await _state!.setNotifyValue(true);
      await _status!.setNotifyValue(true);
      lastError = '';
      _setState(BleLinkState.connected);
      // Premier état : le module le notifie en réponse à "info"
      await sendCommand({'command': 'info'});
    } catch (e) {
      lastError = e.toString();
      _clearCharacteristics();
      await device.disconnect();
      _setState(BleLinkState.disconnected);
      _scheduleRetry();
    }
  }

  void _onState(List<int> raw) {
    try {
      onRadiatorState?.call(
        jsonDecode(utf8.decode(raw)) as Map<String, dynamic>,
      );
    } catch (_) {
      // notification tronquée ou invalide : ignorée
    }
  }

  void _scheduleRetry() {
    _retry?.cancel();
    if (_wanted) _retry = Timer(_retryDelay, _tryConnect);
  }

  void _clearCharacteristics() {
    _stateSub?.cancel();
    _stateSub = null;
    _config = null;
    _state = null;
    _command = null;
    _status = null;
    _ota = null;
  }

  void _setState(BleLinkState s) {
    state = s;
    onStateChanged?.call(s);
  }

  bool get isConnected => state == BleLinkState.connected;

  // ── Commandes (mêmes JSON que MQTT, cf. esp32/WarmCtrl/MQTT.md) ────────
  /// Envoie [command] et renvoie le message du module ; lève
  /// [BleException] si elle est refusée ou sans réponse.
  Future<String> sendCommand(Map<String, dynamic> command) =>
      _request(_command, command);

  // ── Configuration ──────────────────────────────────────────────────────
  Future<Map<String, dynamic>> readConfig() async {
    final raw = await _requireChar(_config).read();
    return jsonDecode(utf8.decode(raw)) as Map<String, dynamic>;
  }

  /// Envoie [values] au module, qui enregistre puis redémarre.
  Future<String> writeConfig(Map<String, dynamic> values) =>
      _request(_config, values, allowLongWrite: true);

  // ── Mise à jour du firmware ────────────────────────────────────────────
  bool get otaRunning => _otaRunning;

  /// Envoie l'image [firmware] (.bin) au module, qui la vérifie (MD5) puis
  /// redémarre dessus. [onProgress] reçoit la fraction envoyée (0..1).
  Future<String> updateFirmware(
    Uint8List firmware, {
    void Function(double)? onProgress,
  }) async {
    final ota = _requireChar(_ota);
    final status = _requireChar(_status);
    _otaRunning = true;
    String? error;
    // Une erreur d'écriture côté module est signalée par STATUS pendant l'envoi
    final errorSub = status.onValueReceived.listen((raw) {
      try {
        final s = jsonDecode(utf8.decode(raw)) as Map<String, dynamic>;
        if (s['ok'] != true) error = s['message'] as String? ?? 'erreur';
      } catch (_) {}
    });
    try {
      // Connexion rapide (intervalle court) : beaucoup plus de débit
      await device.requestConnectionPriority(
        connectionPriorityRequest: ConnectionPriority.high,
      );
      await _request(_command, {
        'command': 'ota_begin',
        'size': firmware.length,
        'md5': md5.convert(firmware).toString(),
      });
      final chunk = device.mtuNow - 3;
      for (var offset = 0; offset < firmware.length; offset += chunk) {
        if (error != null) throw BleException(error!);
        final end = (offset + chunk < firmware.length)
            ? offset + chunk
            : firmware.length;
        // Avec réponse : le module acquitte chaque morceau une fois écrit en flash
        await ota.write(firmware.sublist(offset, end));
        onProgress?.call(end / firmware.length);
      }
      return await _request(_command, {
        'command': 'ota_end',
      }, timeout: _otaEndTimeout);
    } catch (e) {
      if (isConnected) {
        try {
          await _command?.write(
            utf8.encode(jsonEncode({'command': 'ota_abort'})),
          );
        } catch (_) {}
      }
      rethrow;
    } finally {
      await errorSub.cancel();
      _otaRunning = false;
      try {
        await device.requestConnectionPriority(
          connectionPriorityRequest: ConnectionPriority.balanced,
        );
      } catch (_) {}
    }
  }

  Future<String> _request(
    BluetoothCharacteristic? target,
    Map<String, dynamic> payload, {
    bool allowLongWrite = false,
    Duration timeout = _statusTimeout,
  }) async {
    final c = _requireChar(target);
    // S'abonner avant d'écrire : la notification peut arriver très vite
    final reply = _requireChar(_status).onValueReceived.first.timeout(
      timeout,
      onTimeout: () => throw const BleException('pas de réponse du module'),
    );
    await c.write(
      utf8.encode(jsonEncode(payload)),
      allowLongWrite: allowLongWrite,
    );
    final status = jsonDecode(utf8.decode(await reply)) as Map<String, dynamic>;
    final message = status['message'] as String? ?? '';
    if (status['ok'] != true) {
      throw BleException(message);
    }
    return message;
  }

  BluetoothCharacteristic _requireChar(BluetoothCharacteristic? c) {
    if (c == null) throw const BleException('module non connecté');
    return c;
  }
}

class BleException implements Exception {
  const BleException(this.message);
  final String message;

  @override
  String toString() => message;
}

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:provider/provider.dart';
import 'app_state.dart';
import 'ble_service.dart';

/// Recherche des radiateurs WarmCtrl à portée et ajout à la liste.
class DeviceScanScreen extends StatefulWidget {
  const DeviceScanScreen({super.key});

  @override
  State<DeviceScanScreen> createState() => _DeviceScanScreenState();
}

class _DeviceScanScreenState extends State<DeviceScanScreen> {
  String? _error;

  @override
  void initState() {
    super.initState();
    _scan();
  }

  @override
  void dispose() {
    BleService.stopScan();
    super.dispose();
  }

  Future<void> _scan() async {
    setState(() => _error = null);
    try {
      await BleService.startScan();
    } catch (e) {
      if (mounted) setState(() => _error = 'Scan impossible : $e');
    }
  }

  Future<void> _select(ScanResult r) async {
    final state = context.read<AppState>();
    final id = r.device.remoteId.str;
    if (state.contains(id)) return;
    await BleService.stopScan();
    state.add(id, _name(r));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('${_name(r)} ajouté'),
        behavior: SnackBarBehavior.floating,
      ),
    );
    Navigator.pop(context);
  }

  String _name(ScanResult r) =>
      r.device.advName.isNotEmpty ? r.device.advName : r.device.remoteId.str;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Ajouter un radiateur'),
        backgroundColor: Colors.black87,
        foregroundColor: Colors.white,
      ),
      body: Column(
        children: [
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: Text(_error!, style: const TextStyle(color: Colors.red)),
            ),
          Expanded(
            child: StreamBuilder<List<ScanResult>>(
              stream: BleService.scanResults,
              initialData: const [],
              builder: (_, snap) {
                final results = snap.data!;
                if (results.isEmpty) {
                  return const Center(
                    child: Text(
                      'Aucun radiateur trouvé (allumé et à portée ?)',
                    ),
                  );
                }
                return ListView(
                  children: [
                    for (final r in results)
                      ListTile(
                        leading: const Icon(Icons.bluetooth),
                        title: Text(_name(r)),
                        subtitle: Text(
                          '${r.device.remoteId.str} · ${r.rssi} dBm',
                        ),
                        // Déjà dans la liste : coché, non sélectionnable
                        trailing: state.contains(r.device.remoteId.str)
                            ? const Icon(Icons.check, color: Colors.green)
                            : const Icon(Icons.add),
                        onTap: () => _select(r),
                      ),
                  ],
                );
              },
            ),
          ),
          StreamBuilder<bool>(
            stream: BleService.isScanning,
            initialData: false,
            builder: (_, snap) => Padding(
              padding: const EdgeInsets.all(16),
              child: FilledButton.icon(
                onPressed: snap.data! ? null : _scan,
                icon: snap.data!
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.search),
                label: Text(snap.data! ? 'Recherche…' : 'Rechercher'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

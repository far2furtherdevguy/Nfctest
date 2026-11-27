import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const CustomNfcApp());
}

class CustomNfcApp extends StatelessWidget {
  const CustomNfcApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Custom NFC Test',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        useMaterial3: true,
        colorSchemeSeed: Colors.teal,
      ),
      home: const TestScreen(),
    );
  }
}

class _Sample {
  final DateTime t;
  final int rssi;
  _Sample(this.t, this.rssi);
}

class Peer {
  final String id;
  int type = 1;
  int caps = 0;
  int? lastTapSeq;
  DateTime lastSeen = DateTime.now();
  DateTime? tapObservedAt;
  final List<_Sample> samples = [];

  Peer(this.id);

  void addRssi(int rssi, DateTime now) {
    samples.add(_Sample(now, rssi));
    samples.removeWhere(
        (s) => now.difference(s.t) > const Duration(milliseconds: 1500));
    while (samples.length > 8) {
      samples.removeAt(0);
    }
  }

  double? get avgRssi {
    if (samples.isEmpty) return null;
    var sum = 0;
    for (final s in samples) {
      sum += s.rssi;
    }
    return sum / samples.length;
  }

  String get kind => type == 2 ? 'Tablet' : 'Phone';
}

class _Flag {
  final bool ok;
  final String msg;
  _Flag(this.ok, this.msg);
}

enum Phase { starting, running, success, error }

class TestScreen extends StatefulWidget {
  const TestScreen({super.key});

  @override
  State<TestScreen> createState() => _TestScreenState();
}

class _TestScreenState extends State<TestScreen>
    with SingleTickerProviderStateMixin {
  static const MethodChannel _control = MethodChannel('custom_nfc/control');
  static const EventChannel _events = EventChannel('custom_nfc/events');

  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..repeat(reverse: true);

  StreamSubscription<dynamic>? _sub;
  Timer? _timer;

  Phase _phase = Phase.starting;
  String _error = '';
  String _myId = '';
  bool _isTablet = false;
  bool _useUltra = true;
  double _threshold = -50;
  double _level = 0;

  final Map<String, Peer> _peers = {};
  final Map<String, _Flag> _flags = {};
  final List<String> _log = [];
  DateTime? _myTapAt;
  DateTime? _ultraAt;

  String _method = '';
  String _winnerName = '';
  double _winnerRssi = 0;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      final now = DateTime.now();
      _peers.removeWhere(
          (k, p) => now.difference(p.lastSeen) > const Duration(seconds: 10));
      _evaluate();
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _sub?.cancel();
    _pulse.dispose();
    unawaited(_control.invokeMethod<void>('stop').catchError((Object _) {}));
    super.dispose();
  }

  // ---------------- engine control ----------------

  Future<void> _start() async {
    if (!mounted) return;
    setState(() {
      _phase = Phase.starting;
      _error = '';
      _peers.clear();
      _flags.clear();
      _log.clear();
      _myTapAt = null;
      _ultraAt = null;
      _level = 0;
    });
    await _sub?.cancel();
    _sub = _events.receiveBroadcastStream().listen(
      _onEvent,
      onError: (Object e) => _addLog('Event error: $e'),
    );
    await Future<void>.delayed(const Duration(milliseconds: 150));
    try {
      final ok =
          await _control.invokeMethod<bool>('requestPermissions') ?? false;
      if (!ok) {
        _fail('Bluetooth permission is required. Allow it, then tap Retry.');
        return;
      }
      final res = await _control
          .invokeMapMethod<String, dynamic>('start', {'ultrasound': _useUltra});
      if (res == null || res['ok'] != true) {
        _fail((res?['error'] as String?) ?? 'Could not start.');
        return;
      }
      if (!mounted) return;
      setState(() {
        _phase = Phase.running;
        _myId = (res['id'] as String?) ?? '';
        _isTablet = res['isTablet'] == true;
      });
    } on PlatformException catch (e) {
      _fail(e.message ?? e.code);
    } on MissingPluginException {
      _fail('Native side missing - rebuild the app.');
    }
  }

  void _fail(String msg) {
    if (!mounted) return;
    setState(() {
      _phase = Phase.error;
      _error = msg;
    });
  }

  Future<void> _restart() async {
    try {
      await _control.invokeMethod<bool>('stop');
    } catch (_) {}
    await _start();
  }

  Future<void> _simulateTap() async {
    try {
      await _control.invokeMethod<bool>('manualTap');
    } catch (_) {}
  }

  void _testAgain() {
    setState(() {
      _myTapAt = null;
      _ultraAt = null;
      for (final p in _peers.values) {
        p.tapObservedAt = null;
      }
      _phase = Phase.running;
    });
  }

  // ---------------- events ----------------

  void _addLog(String s) {
    final t = DateTime.now().toIso8601String().substring(11, 19);
    _log.insert(0, '$t  $s');
    while (_log.length > 8) {
      _log.removeLast();
    }
  }

  void _onEvent(dynamic raw) {
    if (raw is! Map) return;
    final now = DateTime.now();
    final type = raw['type'];
    switch (type) {
      case 'peer':
        _onPeer(raw, now);
        break;
      case 'tap':
        _myTapAt = now;
        _addLog('My tap detected');
        break;
      case 'ultra':
        _ultraAt = now;
        _addLog('Ultrasound heard');
        break;
      case 'level':
        _level = ((raw['level'] as num?) ?? 0).toDouble();
        break;
      case 'state':
        final key = raw['key'] as String?;
        if (key != null) {
          _flags[key] = _Flag(raw['ok'] == true, (raw['msg'] as String?) ?? '');
        }
        break;
    }
    _evaluate();
    if (mounted) setState(() {});
  }

  void _onPeer(Map<dynamic, dynamic> raw, DateTime now) {
    final id = raw['id'] as String;
    final rssi = (raw['rssi'] as num).toInt();
    final tapSeq = (raw['tapSeq'] as num).toInt();
    var peer = _peers[id];
    if (peer == null) {
      peer = Peer(id);
      peer.lastTapSeq = tapSeq;
      _peers[id] = peer;
      _addLog('Found device $id');
    } else if (peer.lastTapSeq != tapSeq) {
      peer.lastTapSeq = tapSeq;
      peer.tapObservedAt = now;
      _addLog('Other device tapped');
    }
    peer.type = (raw['devType'] as num).toInt();
    peer.caps = (raw['caps'] as num).toInt();
    peer.lastSeen = now;
    peer.addRssi(rssi, now);
  }

  // ---------------- Custom NFC decision ----------------

  void _evaluate() {
    if (_phase != Phase.running) return;
    final now = DateTime.now();
    for (final p in _peers.values) {
      if (now.difference(p.lastSeen) > const Duration(seconds: 2)) continue;
      final avg = p.avgRssi;
      if (avg == null || avg < _threshold) continue; // not close enough

      var tapSync = false;
      final mine = _myTapAt;
      final theirs = p.tapObservedAt;
      if (mine != null && theirs != null) {
        tapSync = mine.difference(theirs).abs() <=
            const Duration(milliseconds: 1200);
      }
      var ultra = false;
      final u = _ultraAt;
      if (_useUltra && u != null) {
        ultra = now.difference(u) <= const Duration(milliseconds: 1500);
      }
      if (tapSync || ultra) {
        _onTriggered(p, avg, tapSync ? 'BLE proximity + tap sync' : 'BLE proximity + ultrasound');
        return;
      }
    }
  }

  void _onTriggered(Peer p, double avg, String method) {
    _phase = Phase.success;
    _method = method;
    _winnerName = '${p.kind} #${p.id}';
    _winnerRssi = avg;
    _addLog('CUSTOM NFC TRIGGERED');
    HapticFeedback.heavyImpact();
    SystemSound.play(SystemSoundType.click);
  }

  // ---------------- UI ----------------

  @override
  Widget build(BuildContext context) {
    Widget body;
    switch (_phase) {
      case Phase.success:
        body = _buildSuccess();
        break;
      case Phase.error:
        body = _buildError();
        break;
      case Phase.starting:
        body = const Center(child: CircularProgressIndicator());
        break;
      case Phase.running:
        body = _buildRunning();
        break;
    }
    return Scaffold(body: SafeArea(child: body));
  }

  Widget _buildError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, size: 80, color: Colors.redAccent),
            const SizedBox(height: 16),
            Text(_error,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 18)),
            const SizedBox(height: 24),
            FilledButton(onPressed: _start, child: const Text('Retry')),
          ],
        ),
      ),
    );
  }

  Widget _buildSuccess() {
    return Container(
      color: Colors.green.shade700,
      width: double.infinity,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.check_circle, size: 160, color: Colors.white),
              const SizedBox(height: 16),
              const Text(
                'CUSTOM NFC WORKS',
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.bold,
                    color: Colors.white),
              ),
              const SizedBox(height: 16),
              Text('Connected to $_winnerName',
                  style: const TextStyle(fontSize: 18, color: Colors.white)),
              const SizedBox(height: 6),
              Text('Trigger: $_method',
                  style: const TextStyle(fontSize: 16, color: Colors.white)),
              const SizedBox(height: 6),
              Text('Signal: ${_winnerRssi.round()} dBm',
                  style: const TextStyle(fontSize: 16, color: Colors.white)),
              const SizedBox(height: 32),
              FilledButton(
                style: FilledButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: Colors.green.shade900),
                onPressed: _testAgain,
                child: const Text('Test again'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Peer? _nearest() {
    final now = DateTime.now();
    Peer? best;
    double bestAvg = -1000;
    for (final p in _peers.values) {
      if (now.difference(p.lastSeen) > const Duration(seconds: 3)) continue;
      final a = p.avgRssi;
      if (a != null && a > bestAvg) {
        best = p;
        bestAvg = a;
      }
    }
    return best;
  }

  String _distanceLabel(double a) {
    if (a >= -45) return 'touching';
    if (a >= -60) return 'very close';
    if (a >= -75) return 'near';
    return 'far';
  }

  String _ago(DateTime? t) {
    if (t == null) return 'never';
    final ms = DateTime.now().difference(t).inMilliseconds;
    if (ms > 60000) return '>1 min ago';
    return '${(ms / 1000).toStringAsFixed(1)} s ago';
  }

  Widget _row(String label, String value, {bool? ok}) {
    Color? c;
    if (ok == true) c = Colors.greenAccent;
    if (ok == false) c = Colors.redAccent;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(
              width: 110,
              child: Text(label, style: const TextStyle(color: Colors.white70))),
          Expanded(child: Text(value, style: TextStyle(color: c))),
        ],
      ),
    );
  }

  Widget _buildRunning() {
    final near = _nearest();
    final avg = near?.avgRssi;
    final adv = _flags['adv'];
    final scan = _flags['scan'];
    final acc = _flags['accel'];
    final mic = _flags['mic'];
    final loc = _flags['loc'];

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('Custom NFC Test',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
        const SizedBox(height: 4),
        Text('This device: ${_isTablet ? "Tablet" : "Phone"} #$_myId',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70)),
        const SizedBox(height: 20),
        Center(
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.85, end: 1.0).animate(
                CurvedAnimation(parent: _pulse, curve: Curves.easeInOut)),
            child: Container(
              width: 180,
              height: 180,
              decoration: const BoxDecoration(
                  shape: BoxShape.circle, color: Color(0x3326A69A)),
              child: const Icon(Icons.nfc, size: 90),
            ),
          ),
        ),
        const SizedBox(height: 12),
        const Text('Open this app on both devices,\nthen touch them together',
            textAlign: TextAlign.center, style: TextStyle(fontSize: 18)),
        const SizedBox(height: 20),
        _row('Bluetooth TX', adv?.msg ?? '...', ok: adv?.ok),
        _row('Bluetooth RX', scan?.msg ?? '...', ok: scan?.ok),
        _row('Tap sensor', acc?.msg ?? '...', ok: acc?.ok),
        if (_useUltra) _row('Ultrasound', mic?.msg ?? '...', ok: mic?.ok),
        if (loc != null) _row('Location', loc.msg, ok: loc.ok),
        const Divider(height: 24),
        _row(
          'Other device',
          near == null
              ? 'not found yet'
              : '${near.kind} #${near.id}  ${avg!.round()} dBm (${_distanceLabel(avg)})',
          ok: near != null,
        ),
        _row('My last tap', _ago(_myTapAt)),
        _row(
            'Their last tap',
            near == null ? 'never' : _ago(near.tapObservedAt)),
        if (_useUltra) _row('Ultrasound heard', _ago(_ultraAt)),
        if (_useUltra)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: LinearProgressIndicator(value: _level),
          ),
        const SizedBox(height: 8),
        Text('Closeness threshold: ${_threshold.round()} dBm'),
        Slider(
          value: _threshold,
          min: -90,
          max: -30,
          divisions: 60,
          label: '${_threshold.round()} dBm',
          onChanged: (v) => setState(() => _threshold = v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Ultrasound (turn media volume up)'),
          value: _useUltra,
          onChanged: (v) {
            _useUltra = v;
            _restart();
          },
        ),
        const SizedBox(height: 4),
        OutlinedButton(
          onPressed: _simulateTap,
          child: const Text('Simulate tap (press on both devices together)'),
        ),
        const SizedBox(height: 16),
        const Text('Log', style: TextStyle(color: Colors.white70)),
        for (final l in _log)
          Text(l, style: const TextStyle(fontSize: 12, color: Colors.white60)),
      ],
    );
  }
}

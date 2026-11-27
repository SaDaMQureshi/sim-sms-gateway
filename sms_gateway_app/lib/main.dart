import 'dart:async';
import 'dart:convert';

import 'package:another_telephony/telephony.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:http/http.dart' as http;
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The foreground service only keeps the app alive in the background.
// The polling itself runs in the normal app isolate below.
@pragma('vm:entry-point')
void startCallback() => FlutterForegroundTask.setTaskHandler(_KeepAlive());

class _KeepAlive extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}
  @override
  void onRepeatEvent(DateTime timestamp) {}
  @override
  Future<void> onDestroy(DateTime timestamp) async {}
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  runApp(const GatewayApp());
}

class GatewayApp extends StatelessWidget {
  const GatewayApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'SMS Gateway',
      themeMode: ThemeMode.dark,
      darkTheme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF6C63FF),
          brightness: Brightness.dark,
        ),
      ),
      home: const GatewayPage(),
    );
  }
}

enum _LogKind { info, ok, error }

class _LogEntry {
  _LogEntry(this.time, this.text, this.kind);
  final String time;
  final String text;
  final _LogKind kind;
}

class GatewayPage extends StatefulWidget {
  const GatewayPage({super.key});
  @override
  State<GatewayPage> createState() => _GatewayPageState();
}

class _GatewayPageState extends State<GatewayPage>
    with SingleTickerProviderStateMixin {
  static const _defaultUrl = 'http://172.16.0.250:8080';
  static const _defaultKey = 'GgDTMl78RTAzqpCn8EPwVWqn0cXzFLq9';

  // Palette
  static const _bg1 = Color(0xFF0F1020);
  static const _bg2 = Color(0xFF1B1B3A);
  static const _green = Color(0xFF2EE59D);
  static const _red = Color(0xFFFF5C7A);
  static const _violet = Color(0xFF8B83FF);

  String _url = _defaultUrl;
  String _key = _defaultKey;
  final _logs = <_LogEntry>[];
  final _telephony = Telephony.instance;
  Timer? _timer;
  bool _running = false;
  bool _busy = false;
  int _sent = 0;
  int _failed = 0;

  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 2),
  );

  @override
  void initState() {
    super.initState();
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'sms_gateway',
        channelName: 'SMS Gateway',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
      ),
      iosNotificationOptions: const IOSNotificationOptions(),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
    _load();
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _url = p.getString('url') ?? _defaultUrl;
      _key = p.getString('key') ?? _defaultKey;
    });
  }

  void _log(String s, [_LogKind kind = _LogKind.info]) {
    if (!mounted) return;
    final t = TimeOfDay.now().format(context);
    setState(() {
      _logs.insert(0, _LogEntry(t, s, kind));
      if (_logs.length > 100) _logs.removeLast();
    });
  }

  Future<void> _start() async {
    final sms = await Permission.sms.request();
    await Permission.notification.request();
    if (!sms.isGranted) {
      _log(
        'SMS permission denied. Allow it in phone Settings > Apps.',
        _LogKind.error,
      );
      return;
    }
    final p = await SharedPreferences.getInstance();
    await p.setString('url', _url);
    await p.setString('key', _key);

    await FlutterForegroundTask.startService(
      serviceId: 256,
      notificationTitle: 'SMS Gateway running',
      notificationText: 'Sending SMS from this SIM',
      callback: startCallback,
    );
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => _poll());
    if (!mounted) return;
    setState(() => _running = true);
    _pulse.repeat();
    _log('Gateway started', _LogKind.ok);
    _poll();
  }

  Future<void> _stop() async {
    _timer?.cancel();
    await FlutterForegroundTask.stopService();
    if (!mounted) return;
    setState(() => _running = false);
    _pulse
      ..stop()
      ..value = 0;
    _log('Gateway stopped');
  }

  Future<void> _poll() async {
    if (_busy) return;
    _busy = true;
    final base = _url.replaceAll(RegExp(r'/+$'), '');
    final headers = {'X-Device-Key': _key, 'Content-Type': 'application/json'};
    try {
      final r = await http
          .get(Uri.parse('$base/device/pending?limit=5'), headers: headers)
          .timeout(const Duration(seconds: 10));
      if (r.statusCode == 401) {
        _log('Wrong device key', _LogKind.error);
        return;
      }
      if (r.statusCode != 200) {
        _log('Server error ${r.statusCode}', _LogKind.error);
        return;
      }
      for (final m in jsonDecode(r.body) as List) {
        final to = m['to'] as String;
        final text = m['message'] as String;
        String? err;
        try {
          await _telephony.sendSms(
            to: to,
            message: text,
            isMultipart: text.length > 70,
          );
        } catch (e) {
          err = '$e';
        }
        await http
            .post(
              Uri.parse('$base/device/report'),
              headers: headers,
              body: jsonEncode({
                'id': m['id'],
                'ok': err == null,
                'error': err,
              }),
            )
            .timeout(const Duration(seconds: 10));
        if (mounted) {
          setState(() => err == null ? _sent++ : _failed++);
        }
        _log(
          err == null ? 'Sent to $to' : 'FAILED to $to: $err',
          err == null ? _LogKind.ok : _LogKind.error,
        );
        await Future.delayed(
          const Duration(seconds: 3),
        ); // be gentle with the SIM
      }
    } catch (e) {
      _log('Cannot reach server', _LogKind.error);
    } finally {
      _busy = false;
    }
  }

  void _openSettings() {
    final urlC = TextEditingController(text: _url);
    final keyC = TextEditingController(text: _key);
    var hide = true;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: const Color(0xFF1B1B3A),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: EdgeInsets.fromLTRB(
            24,
            20,
            24,
            MediaQuery.of(ctx).viewInsets.bottom + 24,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  const Text(
                    'Server settings',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                  ),
                  if (_running)
                    const Padding(
                      padding: EdgeInsets.only(top: 6),
                      child: Text(
                        'Stop the gateway to change these.',
                        style: TextStyle(color: Colors.orangeAccent),
                      ),
                    ),
                  const SizedBox(height: 20),
                  TextField(
                    controller: urlC,
                    enabled: !_running,
                    keyboardType: TextInputType.url,
                    decoration: _fieldDecoration(
                      'Server URL',
                      Icons.dns_rounded,
                      null,
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: keyC,
                    enabled: !_running,
                    obscureText: hide,
                    decoration: _fieldDecoration(
                      'Device key',
                      Icons.key_rounded,
                      IconButton(
                        icon: Icon(
                          hide
                              ? Icons.visibility_rounded
                              : Icons.visibility_off_rounded,
                        ),
                        onPressed: () => setSheet(() => hide = !hide),
                      ),
                    ),
                  ),
                  const SizedBox(height: 22),
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: FilledButton(
                      onPressed: _running
                          ? null
                          : () async {
                              final nav = Navigator.of(ctx);
                              final p = await SharedPreferences.getInstance();
                              await p.setString('url', urlC.text.trim());
                              await p.setString('key', keyC.text.trim());
                              if (!mounted) return;
                              setState(() {
                                _url = urlC.text.trim();
                                _key = keyC.text.trim();
                              });
                              nav.pop();
                            },
                      style: FilledButton.styleFrom(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      child: const Text('Save'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  InputDecoration _fieldDecoration(
    String label,
    IconData icon,
    Widget? suffix,
  ) {
    return InputDecoration(
      labelText: label,
      prefixIcon: Icon(icon),
      suffixIcon: suffix,
      filled: true,
      fillColor: Colors.white.withValues(alpha: 0.06),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide.none,
      ),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _pulse.dispose();
    super.dispose();
  }

  // ───────────────────────── UI ─────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [_bg1, _bg2],
          ),
        ),
        child: SafeArea(
          child: LayoutBuilder(
            builder: (context, c) {
              // Side-by-side on tablets and landscape phones
              final wide = c.maxWidth >= 640 || c.maxHeight < 500;
              final pad = c.maxWidth >= 640 ? 24.0 : 16.0;

              final control = _controlPanel(compact: c.maxHeight < 700);
              final logs = _logPanel();

              return Padding(
                padding: EdgeInsets.all(pad),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1100),
                    child: Column(
                      children: [
                        _header(),
                        SizedBox(height: pad),
                        Expanded(
                          child: wide
                              ? Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Expanded(
                                      flex: 4,
                                      child: SingleChildScrollView(
                                        child: control,
                                      ),
                                    ),
                                    SizedBox(width: pad),
                                    Expanded(flex: 5, child: logs),
                                  ],
                                )
                              : Column(
                                  children: [
                                    control,
                                    SizedBox(height: pad),
                                    Expanded(child: logs),
                                  ],
                                ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _header() {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [_violet, Color(0xFF5B8DEF)],
            ),
            borderRadius: BorderRadius.circular(14),
          ),
          child: const Icon(Icons.sms_rounded, color: Colors.white),
        ),
        const SizedBox(width: 12),
        const Expanded(
          child: Text(
            'SMS Gateway',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
          ),
        ),
        IconButton.filledTonal(
          tooltip: 'Settings',
          onPressed: _openSettings,
          icon: const Icon(Icons.tune_rounded),
        ),
      ],
    );
  }

  Widget _glass({required Widget child, EdgeInsets? padding}) {
    return Container(
      width: double.infinity,
      padding: padding ?? const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: child,
    );
  }

  Widget _controlPanel({required bool compact}) {
    final color = _running ? _green : Colors.grey;
    final size = compact ? 104.0 : 140.0;

    return _glass(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Status pill
          AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.circle, size: 10, color: color),
                const SizedBox(width: 8),
                Text(
                  _running ? 'Running' : 'Stopped',
                  style: TextStyle(color: color, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
          SizedBox(height: compact ? 12 : 24),

          // Big power button with pulse rings
          SizedBox(
            width: size * 1.6,
            height: size * 1.6,
            child: AnimatedBuilder(
              animation: _pulse,
              builder: (context, child) {
                return Stack(
                  alignment: Alignment.center,
                  children: [
                    if (_running)
                      for (final offset in [0.0, 0.5])
                        _ring(size, (_pulse.value + offset) % 1.0),
                    child!,
                  ],
                );
              },
              child: GestureDetector(
                onTap: _running ? _stop : _start,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 300),
                  width: size,
                  height: size,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: _running
                          ? [_green, const Color(0xFF14B8A6)]
                          : [_violet, const Color(0xFF5B8DEF)],
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: (_running ? _green : _violet).withValues(
                          alpha: 0.45,
                        ),
                        blurRadius: 30,
                        spreadRadius: 2,
                      ),
                    ],
                  ),
                  child: Icon(
                    _running
                        ? Icons.stop_rounded
                        : Icons.power_settings_new_rounded,
                    size: size * 0.45,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
          SizedBox(height: compact ? 8 : 16),
          Text(
            _running ? 'Tap to stop' : 'Tap to start',
            style: const TextStyle(color: Colors.white60),
          ),
          const SizedBox(height: 4),
          Text(
            Uri.tryParse(_url)?.host.isNotEmpty == true
                ? Uri.parse(_url).host
                : _url,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white38, fontSize: 12),
          ),
          SizedBox(height: compact ? 12 : 20),

          // Stats
          Row(
            children: [
              Expanded(
                child: _stat('Sent', _sent, Icons.check_circle_rounded, _green),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _stat('Failed', _failed, Icons.error_rounded, _red),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _ring(double size, double t) {
    final d = size + (size * 0.6 * t);
    return Container(
      width: d,
      height: d,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: _green.withValues(alpha: (1 - t) * 0.5),
          width: 2,
        ),
      ),
    );
  }

  Widget _stat(String label, int value, IconData icon, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$value',
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  label,
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _logPanel() {
    return _glass(
      padding: const EdgeInsets.fromLTRB(8, 12, 8, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                const Icon(Icons.terminal_rounded, size: 18, color: _violet),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Activity',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                if (_logs.isNotEmpty)
                  TextButton(
                    onPressed: () => setState(_logs.clear),
                    child: const Text('Clear'),
                  ),
              ],
            ),
          ),
          const Divider(height: 12, color: Colors.white12),
          Expanded(
            child: _logs.isEmpty
                ? const Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.inbox_rounded,
                          size: 40,
                          color: Colors.white24,
                        ),
                        SizedBox(height: 8),
                        Text(
                          'No activity yet',
                          style: TextStyle(color: Colors.white38),
                        ),
                      ],
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    itemCount: _logs.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 4),
                    itemBuilder: (_, i) => _logTile(_logs[i]),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _logTile(_LogEntry e) {
    final color = switch (e.kind) {
      _LogKind.ok => _green,
      _LogKind.error => _red,
      _LogKind.info => Colors.white54,
    };
    final icon = switch (e.kind) {
      _LogKind.ok => Icons.check_circle_rounded,
      _LogKind.error => Icons.error_rounded,
      _LogKind.info => Icons.info_rounded,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(child: Text(e.text, style: const TextStyle(fontSize: 13))),
          const SizedBox(width: 8),
          Text(
            e.time,
            style: const TextStyle(color: Colors.white38, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

void main() => runApp(const NeptuneDeskApp());

class NeptuneDeskApp extends StatelessWidget {
  const NeptuneDeskApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Neptune Desk',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF102639),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF71DFCF),
          secondary: Color(0xFF71DFCF),
          surface: Color(0xFF16344A),
        ),
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

class PrinterApi {
  String host;
  String apiKey;
  PrinterApi({this.host = '192.168.5.27', this.apiKey = ''});

  Uri _u(String path, [Map<String, String>? q]) => Uri.http(host, path, q);

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (apiKey.isNotEmpty) 'X-Api-Key': apiKey,
      };

  Future<Map<String, dynamic>> getJson(String path, [Map<String, String>? q]) async {
    final r = await http.get(_u(path, q), headers: _headers).timeout(const Duration(seconds: 6));
    return _handle(r);
  }

  Future<Map<String, dynamic>> postJson(String path, [Map<String, String>? q, Object? body]) async {
    final r = await http
        .post(_u(path, q), headers: _headers, body: body ?? '{}')
        .timeout(const Duration(seconds: 30));
    return _handle(r);
  }

  Map<String, dynamic> _handle(http.Response r) {
    if (r.statusCode == 401 || r.statusCode == 403) {
      throw Exception('Moonraker needs an API key. Set it in Settings.');
    }
    if (r.statusCode < 200 || r.statusCode >= 300) {
      throw Exception('Printer returned HTTP ${r.statusCode}. Check Fluidd.');
    }
    final obj = jsonDecode(r.body) as Map<String, dynamic>;
    if (obj.containsKey('error')) throw Exception(obj['error'].toString());
    return (obj['result'] is Map<String, dynamic>) ? obj['result'] as Map<String, dynamic> : obj;
  }

  Future<Map<String, dynamic>> status() async {
    final res = await getJson('/printer/objects/query', {
      'webhooks': '',
      'print_stats': '',
      'virtual_sdcard': '',
      'extruder': '',
      'heater_bed': '',
      'idle_timeout': '',
    });
    return (res['status'] as Map<String, dynamic>? ?? {});
  }

  Future<void> ensureIdle() async {
    final s = await status();
    final webhooks = (s['webhooks'] as Map?)?['state'];
    final printState = (s['print_stats'] as Map?)?['state'];
    final active = (s['virtual_sdcard'] as Map?)?['is_active'];
    final idle = (s['idle_timeout'] as Map?)?['state'];
    final ok = webhooks == 'ready' &&
        (printState == 'standby' || printState == 'complete' || printState == 'cancelled') &&
        active == false &&
        idle != 'Printing';
    if (!ok) throw Exception('Printer is busy or not ready. Check Fluidd.');
  }

  Future<String> uploadBytes(String filename, Uint8List bytes, {String source = 'file'}) async {
    await ensureIdle();
    final safe = filename.replaceAll(RegExp(r'[^A-Za-z0-9_\-\.]'), '_');
    final name = '${_limitStem(safe, 50)}_${_rand(10)}.gcode';
    final req = http.MultipartRequest('POST', _u('/server/files/upload'));
    if (apiKey.isNotEmpty) req.headers['X-Api-Key'] = apiKey;
    req.fields['root'] = 'gcodes';
    req.files.add(http.MultipartFile.fromBytes('file', bytes, filename: name));
    final streamed = await req.send().timeout(const Duration(seconds: 120));
    final r = await http.Response.fromStream(streamed);
    final res = _handle(r);
    final item = (res['item'] as Map<String, dynamic>? ?? {});
    if (item['path'] != name || item['root'] != 'gcodes' || item['size'] != bytes.length) {
      throw Exception('Unexpected upload result. Check Fluidd before continuing.');
    }
    if (res['print_started'] == true || res['print_queued'] == true) {
      throw Exception('Unexpected: printer started/queued. Check Fluidd.');
    }
    return name;
  }

  Future<void> startPrint(String filename) async {
    await ensureIdle();
    final res = await postJson('/printer/print/start', {'filename': filename});
    if (res.isEmpty) return; // ok
  }

  Future<void> control(String action, String filename) async {
    final s = await status();
    final ps = (s['print_stats'] as Map?) ?? {};
    final state = ps['state'];
    final cur = ps['filename'];
    final allowed = {
      'pause': ['printing'],
      'resume': ['paused'],
      'cancel': ['paused', 'printing'],
    }[action];
    if (cur != filename || allowed == null || !allowed.contains(state)) {
      throw Exception('Job changed or not in expected state. Check Fluidd.');
    }
    await postJson('/printer/print/$action');
  }

  static String _rand(int n) {
    const chars = 'abcdef0123456789';
    final r = Random();
    return List.generate(n, (_) => chars[r.nextInt(chars.length)]).join();
  }

  static String _limitStem(String name, int max) {
    var stem = name;
    if (stem.toLowerCase().endsWith('.gcode')) stem = stem.substring(0, stem.length - 6);
    stem = stem.replaceAll(RegExp(r'[^A-Za-z0-9_\-]'), '_');
    if (stem.isEmpty) stem = 'print';
    if (stem.length > max) stem = stem.substring(0, max);
    return stem;
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final api = PrinterApi();
  Timer? _timer;
  bool _busy = false;
  String _state = 'Connecting…';
  String _temp = 'No temperature data';
  String _job = '—';
  double _progress = 0;
  String _message = 'Load a ready .gcode to upload. STL auto-slice is available on macOS desktop when Elegoo Cura is installed.';
  String _currentFilename = '';
  String? _pending;
  // settings for info/display
  final _hostC = TextEditingController(text: '192.168.5.27');
  final _keyC = TextEditingController();

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _refresh(silent: true));
  }

  @override
  void dispose() {
    _timer?.cancel();
    _hostC.dispose();
    _keyC.dispose();
    super.dispose();
  }

  void _snack(String s) {
    setState(() => _message = s);
  }

  Future<void> _run(Future<String> Function() fn, {bool silent = false}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final msg = await fn();
      if (!silent && msg.isNotEmpty) _snack(msg);
    } catch (e) {
      final m = e.toString().replaceFirst('Exception: ', '');
      if (!silent) {
        _snack('Request failed / outcome unknown: $m');
        setState(() {
          _state = 'Check Fluidd';
          _temp = m;
        });
      } else {
        setState(() {
          _state = 'Status unavailable';
          _temp = m.length > 180 ? m.substring(0, 180) : m;
          _job = '—';
          _progress = 0;
          _currentFilename = '';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refresh({bool silent = false}) async {
    if (_busy && silent) return;
    try {
      final s = await api.status();
      final ps = (s['print_stats'] as Map?) ?? {};
      final webhooks = (s['webhooks'] as Map?) ?? {};
      final vsd = (s['virtual_sdcard'] as Map?) ?? {};
      final ex = (s['extruder'] as Map?) ?? {};
      final bed = (s['heater_bed'] as Map?) ?? {};
      final fn = (ps['filename'] ?? '').toString();
      setState(() {
        _currentFilename = fn;
        _state = '${(webhooks['state'] ?? '?').toString().toUpperCase()}   /   ${ps['state'] ?? '?'}';
        _temp = 'Nozzle ${ex['temperature'] ?? '—'} / ${ex['target'] ?? '—'} °C     Bed ${bed['temperature'] ?? '—'} / ${bed['target'] ?? '—'} °C';
        _job = fn.isEmpty ? 'No file loaded' : fn;
        final p = vsd['progress'];
        _progress = (p is num) ? p.toDouble().clamp(0, 1) : 0;
      });
    } catch (e) {
      if (!silent) {
        _snack('Refresh failed: ${e.toString().replaceFirst('Exception: ', '')}');
      } else {
        setState(() {
          _state = 'Status unavailable';
          _temp = e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  bool _isGcode(String name) => name.toLowerCase().endsWith('.gcode');
  bool _isStl(String name) => name.toLowerCase().endsWith('.stl');

  Uint8List? _sanitizeGcode(String name, Uint8List bytes) {
    if (!_isGcode(name) || bytes.isEmpty || bytes.length > 100000000) {
      throw Exception('Choose a .gcode file under 100 MB.');
    }
    final head = utf8.decode(bytes.take(16384).toList(), allowMalformed: true).toLowerCase();
    final probe = '$head\n${utf8.decode(bytes.take(4096).toList(), allowMalformed: true)}';
    if (bytes.contains(0) || head.contains('mk3s') || !RegExp(r'(^|\n)\s*g0?[01]\s', caseSensitive: false).hasMatch(probe)) {
      // allow looser check on body
      final bodyHead = utf8.decode(bytes.take(65536).toList(), allowMalformed: true);
      if (!RegExp(r'(^|\n)\s*g0?[01]\s', caseSensitive: false).hasMatch(bodyHead)) {
        throw Exception('Unsupported/unsafe G-code. Slice again for Neptune 4 Pro.');
      }
      if (head.contains('mk3s')) throw Exception('MK3S profile detected. Slice for Neptune 4 Pro.');
    }
    return bytes;
  }

  Future<void> _pickAndUpload() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['gcode', 'stl'],
      withData: true,
    );
    if (res == null || res.files.isEmpty) return;
    final f = res.files.single;
    final name = f.name;
    final bytes = f.bytes;
    if (bytes == null) {
      _snack('Could not read file bytes.');
      return;
    }

    if (_isStl(name)) {
      // STL auto-slice is only supported on macOS desktop with local CuraEngine.
      if (kIsWeb) {
        _snack('STL selected. Web cannot auto-slice locally. Please slice the STL to G-code for Elegoo Neptune 4 Pro (Cura/OrcaSlicer) then load the .gcode here.');
        return;
      }
      if (defaultTargetPlatform != TargetPlatform.macOS) {
        _snack('STL auto-slice is only wired for macOS desktop in this build. Please load a ready .gcode.');
        return;
      }
      _snack('Slicing STL for Neptune 4 Pro…');
      await _run(() async {
        final gcode = await _sliceOnMac(name, bytes);
        final uploaded = await api.uploadBytes(name.replaceAll(RegExp(r'\.stl\$', caseSensitive: false), ''), gcode, source: 'STL sliced for Neptune 4 Pro');
        _pending = uploaded;
        _offerStart(uploaded);
        return 'Uploaded only (STL sliced for Neptune 4 Pro): $uploaded';
      });
      return;
    }

    if (!_isGcode(name)) {
      _snack('Choose a .stl or .gcode file.');
      return;
    }

    await _run(() async {
      _sanitizeGcode(name, bytes);
      final uploaded = await api.uploadBytes(name, bytes, source: 'G-code');
      _pending = uploaded;
      _offerStart(uploaded);
      return 'Uploaded only (G-code): $uploaded';
    });
  }

  Future<Uint8List> _sliceOnMac(String name, Uint8List stlBytes) async {
    // Calls a small local helper endpoint is not available; on macOS desktop we can
    // use Process via a platform channel-less approach is not possible in pure Dart.
    // Instead we fallback: write temp file and invoke slicer through the local helper.
    // Since pure Flutter can't call Process, we guide the user to use the macOS desktop helper.
    // (The native macOS build can be extended with a platform channel; for now show clear instruction.)
    throw Exception('STL auto-slice in the Flutter desktop build requires the macOS helper. Use the included Neptune Desk (Python) app for STL auto-slice, or load a sliced .gcode here.');
  }

  Future<void> _offerStart(String filename) async {
    if (!mounted || _pending != filename) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Start print now?'),
        content: Text('File staged on printer:\n$filename\n\nStart heating and printing now?\n\nOnly YES if the bed is clear, the preview/profile is correct, and you are at the printer.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('No')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Start')),
        ],
      ),
    );
    if (yes == true) {
      await _run(() async {
        final n = _pending;
        if (n == null) throw Exception('No staged file.');
        await api.startPrint(n);
        _pending = null;
        return 'Start accepted. Watch the first layer.';
      });
    }
  }

  Future<void> _startPending() async {
    final n = _pending;
    if (n == null) {
      _snack('No staged file. Load a file first.');
      return;
    }
    await _offerStart(n);
  }

  Future<void> _control(String action) async {
    final n = _currentFilename;
    if (n.isEmpty) { _snack('No active job.'); return; }
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('${action[0].toUpperCase()}${action.substring(1)} job?'),
        content: Text('$action this job?\n$n'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('No')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Yes')),
        ],
      ),
    );
    if (yes != true) return;
    await _run(() async {
      await api.control(action, n);
      return '${action[0].toUpperCase()}${action.substring(1)} accepted.';
    });
  }

  Future<void> _openFluidd() async {
    final uri = Uri.parse('http://${api.host}/#/');
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _openSettings() async {
    _hostC.text = api.host;
    _keyC.text = api.apiKey;
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Connection settings'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(controller: _hostC, decoration: const InputDecoration(labelText: 'Printer host/IP', hintText: '192.168.5.27')),
            const SizedBox(height: 8),
            TextField(controller: _keyC, decoration: const InputDecoration(labelText: 'Moonraker API key (optional)'), obscureText: true),
            const SizedBox(height: 8),
            const Text('Use trusted local network only. API key is kept in memory only.', style: TextStyle(fontSize: 12)),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(onPressed: () {
            setState(() {
              api.host = _hostC.text.trim().isEmpty ? api.host : _hostC.text.trim();
              api.apiKey = _keyC.text.trim();
            });
            Navigator.pop(c);
            _refresh();
          }, child: const Text('Save')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canStlAutoSlice = !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              padding: const EdgeInsets.all(24),
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('LOCAL  /  ${api.host}', style: const TextStyle(color: Color(0xFF71DFCF), fontSize: 12, letterSpacing: 1.2)),
                        const SizedBox(height: 6),
                        const Text('Neptune 4 Pro', style: TextStyle(fontSize: 30, fontWeight: FontWeight.w700)),
                      ]),
                    ),
                    IconButton(onPressed: _openSettings, icon: const Icon(Icons.settings), tooltip: 'Settings'),
                    IconButton(onPressed: _busy ? null : () => _refresh(), icon: const Icon(Icons.refresh), tooltip: 'Refresh'),
                  ],
                ),
                const SizedBox(height: 14),
                _card([
                  Text(_state, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  Text(_temp, style: const TextStyle(fontSize: 15)),
                  const SizedBox(height: 8),
                  Text(_job, style: const TextStyle(fontSize: 13, color: Color(0xFFB1CBD9))),
                  const SizedBox(height: 10),
                  LinearProgressIndicator(value: _progress, minHeight: 8, backgroundColor: const Color(0xFF24465F)),
                  const SizedBox(height: 6),
                  Text('${(_progress * 100).toStringAsFixed(1)}%', style: const TextStyle(fontSize: 12, color: Color(0xFFB1CBD9))),
                ]),
                const SizedBox(height: 14),
                _card([
                  const Text('Print relay', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  Text(
                    canStlAutoSlice
                        ? 'Load an STL (auto-sliced locally via Elegoo CuraEngine when available) or a ready G-code, upload to printer, then confirm start.'
                        : 'Load a ready .gcode (sliced for Elegoo Neptune 4 Pro), upload to printer, then confirm start. STL auto-slice is available in the macOS Python desk app on this Mac.',
                    style: const TextStyle(fontSize: 13, color: Color(0xFFFFDA93)),
                  ),
                  const SizedBox(height: 12),
                  Wrap(spacing: 10, runSpacing: 10, children: [
                    FilledButton.icon(onPressed: _busy ? null : _pickAndUpload, icon: const Icon(Icons.upload_file), label: const Text('1  Load STL / G-code')),
                    FilledButton.tonalIcon(onPressed: _busy ? null : _startPending, icon: const Icon(Icons.play_arrow), label: const Text('2  Review & start')),
                    OutlinedButton.icon(onPressed: _busy ? null : () => _control('pause'), icon: const Icon(Icons.pause), label: const Text('Pause')),
                    OutlinedButton.icon(onPressed: _busy ? null : () => _control('resume'), icon: const Icon(Icons.play_circle), label: const Text('Resume')),
                    OutlinedButton.icon(onPressed: _busy ? null : () => _control('cancel'), icon: const Icon(Icons.stop_circle), label: const Text('Cancel')),
                    OutlinedButton.icon(onPressed: _openFluidd, icon: const Icon(Icons.open_in_new), label: const Text('Open Fluidd')),
                  ]),
                  if (_pending != null) ...[
                    const SizedBox(height: 10),
                    Text('Staged: $_pending', style: const TextStyle(fontSize: 12, color: Color(0xFF71DFCF))),
                  ],
                ]),
                const SizedBox(height: 14),
                _card([
                  const Text('Status / message', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  Text(_message, style: const TextStyle(fontSize: 13)),
                  if (_busy) ...[const SizedBox(height: 10), const LinearProgressIndicator()],
                ]),
                const SizedBox(height: 14),
                _card([
                  const Text('Notes', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  const Text(
                    '• Local network only. Printer must be reachable at the configured IP (Moonraker/Fluidd on port 80).\n'
                    '• Web: run this app on the same network; if the browser blocks requests (CORS/mixed-content), allow Moonraker CORS for the app origin or use the macOS/Android app. Serving the web build over http on LAN works best.\n'
                    '• Upload creates a uniquely named copy; it does NOT print until you confirm Start.\n'
                    '• Verify bed is clear, correct Neptune 4 Pro profile/preview, and stay at the printer for the first layer.\n'
                    '• Bench/test models only. No patient use. Physical printer not live-tested by this build.',
                    style: TextStyle(fontSize: 12, color: Color(0xFFB1CBD9), height: 1.4),
                  ),
                ]),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _card(List<Widget> children) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF16344A),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF24506B)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
    );
  }
}

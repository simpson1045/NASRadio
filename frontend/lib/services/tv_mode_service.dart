// TV mode (Nov 29, 2026): the desktop app on the TV PC is also the TV PC's TV screen.
//
// Until now the TV PC ran two programs: this app, and NASRadio TV (tv-app/, an
// Electron shell that showed the server's /cast/tv.html receiver page and
// played through mpv in WASAPI exclusive mode for Dolby/DTS passthrough to
// the Denon). Two players on one PC fought over the audio device: a phone
// "play" sent to this app while a cast was up crashed it (ucrtbase.dll
// access violation, 17:52 and 18:22 on Nov 29), and the phone could only
// ever control the idle desktop copy, never the cast.
//
// TV mode does in this app what NASRadio TV did:
//  * a WebView2 loads the same /cast/tv.html page, with the same
//    `window.nasradioTV` bridge preload.js gave it (setActive + mpv), so the
//    page and the server can't tell the difference;
//  * mpv runs hidden with the exact arguments tv-app/mpv.js used, and its
//    JSON IPC events go to the page untouched;
//  * a cast starting (setActive(true)) takes the window full screen on top;
//    the cast ending puts the window back exactly as it was;
//  * while a cast is up, remote commands (phone, ADMS, media keys) go to the
//    cast through /api/cast/*, and the state the phone mirrors is the cast's.
//
// Opt-in: only where nasradio-tv.json (next to nasradio.exe, or in
// %USERPROFILE%\NASRadioTV as NASRadio TV used it) says "desktop_app": true.
// Rollback = set it false and start NASRadio TV again.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:webview_windows/webview_windows.dart';
import 'package:window_manager/window_manager.dart';

import 'api_service.dart';
import 'app_logger.dart';
import 'auth_http_client.dart';

void _log(String m) => AppLogger.instance.info('📺 [tv-mode] $m');
void _warn(String m) => AppLogger.instance.warning('📺 [tv-mode] $m');

/// The receiver page is laid out at the C2's Cast size (1280x720 CSS px);
/// a bigger screen zooms it up instead of getting a smaller layout. Same as
/// tv-app/main.js fitZoom.
const double _layoutW = 1280;
const double _layoutH = 720;

class TvModeService {
  TvModeService._();
  static final TvModeService instance = TvModeService._();

  bool _enabled = false;
  bool get enabled => _enabled;

  /// True while a cast is up on this screen (the page said setActive(true)).
  final ValueNotifier<bool> active = ValueNotifier<bool>(false);
  bool get isActive => _enabled && active.value;

  /// The page is loaded and the Webview widget can be shown.
  final ValueNotifier<bool> ready = ValueNotifier<bool>(false);

  String _server = '';
  String _player = 'TV';
  String _key = '';
  String get playerName => _player;

  final WebviewController controller = WebviewController();
  _MpvPipe? _mpv;
  bool _mpvAvailable = false;

  // mpv's state, as its events report it.
  bool _paused = true;
  bool _idle = true;
  bool _cacheWait = false;
  double _timePos = 0;
  double? _duration;

  // What the server says is playing (polled while active).
  Map<String, dynamic>? _castStatus;
  Timer? _statusTimer;
  Timer? _reloadTimer;
  int _reloadFails = 0;
  _SavedWindow? _saved;
  double _zoom = 0;

  bool _prepared = false;
  String _mpvExe = '';

  /// Reads the config: is TV mode on for this PC? Call before runApp, so the
  /// first frame already has the TV layer (TvModeLayer reads [enabled] once).
  bool prepare() {
    if (_prepared) return _enabled;
    _prepared = true;
    if (!Platform.isWindows) return false;
    final cfg = _loadConfig();
    if (cfg == null) return false;
    _server = '${cfg['server'] ?? ''}'.replaceAll(RegExp(r'/$'), '');
    _player = '${cfg['player'] ?? 'TV'}';
    _key = '${cfg['key'] ?? ''}';
    if (_server.isEmpty || _key.isEmpty) {
      _warn('nasradio-tv.json needs "server" and a player key; TV mode off');
      return false;
    }
    _mpvExe = '${cfg['mpv'] ?? r'C:\Program Files\MPV Player\mpv.exe'}';
    _enabled = true;
    return true;
  }

  /// Starts mpv and the page if TV mode is on. Safe on any platform.
  Future<void> start() async {
    if (!prepare()) return;
    _log('on for player $_player at $_server');

    final mpvExe = _mpvExe;
    _mpvAvailable = File(mpvExe).existsSync();
    if (_mpvAvailable) {
      _mpv = _MpvPipe(mpvExe, _onMpvEvent);
      await _mpv!.start();
    } else {
      _warn('mpv not found at $mpvExe: the page plays through WebView2 instead');
    }
    try {
      await _startPage();
    } catch (e) {
      _warn('WebView2 failed to start: $e');
    }
  }

  Map<String, dynamic>? _loadConfig() {
    final dirs = <String>[
      File(Platform.resolvedExecutable).parent.path,
      '${Platform.environment['USERPROFILE'] ?? ''}\\NASRadioTV',
    ];
    for (final dir in dirs) {
      final f = File('$dir\\nasradio-tv.json');
      if (!f.existsSync()) continue;
      try {
        final cfg = Map<String, dynamic>.from(jsonDecode(f.readAsStringSync()) as Map);
        if (cfg['desktop_app'] != true) {
          _log('${f.path} found, but "desktop_app" is not true: TV mode off');
          return null;
        }
        final keyFile = File('$dir\\player.key');
        if ((cfg['key'] ?? '').toString().isEmpty && keyFile.existsSync()) {
          cfg['key'] = keyFile.readAsStringSync().trim();
        }
        return cfg;
      } catch (e) {
        _warn('${f.path} unreadable: $e');
        return null;
      }
    }
    return null;
  }

  // ── The page ──────────────────────────────────────────────────────────

  String get _pageUrl => '$_server/cast/tv.html'
      '?player=${Uri.encodeComponent(_player)}&key=${Uri.encodeComponent(_key)}';

  Future<void> _startPage() async {
    final data = '${Platform.environment['LOCALAPPDATA'] ?? ''}\\NASRadio\\TVWebView2';
    // Music has to start without anyone clicking, like on a TV.
    await WebviewController.initializeEnvironment(
      userDataPath: data,
      additionalArguments: '--autoplay-policy=no-user-gesture-required',
    );
    await controller.initialize();
    await controller.setBackgroundColor(Colors.black);
    await controller.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
    await controller.addScriptToExecuteOnDocumentCreated(_bridgeScript());
    controller.webMessage.listen(_onPageMessage);
    // The backend restarts now and then: keep trying until it answers.
    // Backs off 5/10/20/30 s (it retried every 5 s forever); a message from
    // the page means it loaded, which resets the backoff.
    controller.onLoadError.listen((status) {
      final secs = const [5, 10, 20, 30][_reloadFails.clamp(0, 3)];
      _reloadFails++;
      _warn('page failed to load ($status); retrying in $secs s');
      _reloadTimer?.cancel();
      _reloadTimer = Timer(Duration(seconds: secs), () => controller.loadUrl(_pageUrl));
    });
    await controller.loadUrl(_pageUrl);
    ready.value = true;
    _log('page loading');
  }

  /// What tv-app/preload.js exposed, over WebView2's postMessage instead of
  /// Electron IPC. Both directions are JSON.
  String _bridgeScript() => '''
(function () {
  if (window !== window.top || window.nasradioTV) return;
  var cbs = [];
  var post = function (m) { try { window.chrome.webview.postMessage(m); } catch (e) {} };
  window.chrome.webview.addEventListener('message', function (e) {
    for (var i = 0; i < cbs.length; i++) {
      try { cbs[i](e.data); } catch (err) { console.error('[nasradioTV] mpv event', err); }
    }
  });
  window.nasradioTV = {
    setActive: function (on) { post({ t: 'active', on: !!on }); },
    mpv: ${_mpvAvailable ? 'true' : 'false'} ? {
      command: function (args) { post({ t: 'mpv', args: args }); },
      onEvent: function (cb) { cbs.push(cb); }
    } : null
  };
})();
''';

  void _onPageMessage(dynamic msg) {
    if (msg is! Map) return;
    _reloadFails = 0; // the page is up and talking
    switch (msg['t']) {
      case 'active':
        _setActive(msg['on'] == true);
        break;
      case 'mpv':
        final args = msg['args'];
        if (args is List) _mpv?.send(args);
        break;
    }
  }

  void _onMpvEvent(Map<String, dynamic> ev) {
    if (ev['event'] == 'property-change') {
      final d = ev['data'];
      switch (ev['name']) {
        case 'pause':
          _paused = d == true;
          break;
        case 'idle-active':
          _idle = d == true;
          break;
        case 'paused-for-cache':
          _cacheWait = d == true;
          break;
        case 'time-pos':
          if (d is num) _timePos = d.toDouble();
          break;
        case 'duration':
          _duration = d is num ? d.toDouble() : null;
          break;
      }
    }
    if (ready.value) controller.postWebMessage(jsonEncode(ev));
  }

  /// The Webview's size in logical px; zoom the 1280x720 layout to fill it.
  void fitZoom(Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final f = (size.width / _layoutW) < (size.height / _layoutH)
        ? size.width / _layoutW
        : size.height / _layoutH;
    if ((f - _zoom).abs() < 0.001) return;
    _zoom = f;
    controller.setZoomFactor(f);
    _log('zoom ${f.toStringAsFixed(3)} for ${size.width.round()}x${size.height.round()}');
  }

  // ── Taking the screen ─────────────────────────────────────────────────

  Future<void> _setActive(bool on) async {
    if (on == active.value) return;
    _log(on ? 'cast started: taking the screen' : 'cast ended: giving the screen back');
    if (on) {
      onBeforeTakeover?.call();
      try {
        _saved = await _SavedWindow.capture();
      } catch (_) {
        _saved = null;
      }
      active.value = true;
      _keepDisplayAwake(true);
      _pollStatus();
      _statusTimer?.cancel();
      _statusTimer = Timer.periodic(const Duration(seconds: 3), (_) => _pollStatus());
      try {
        if (_saved?.minimized == true) await windowManager.restore();
        await windowManager.setAlwaysOnTop(false);
        await windowManager.setFullScreen(true);
        await windowManager.show(inactive: true);
        await windowManager.setAlwaysOnTop(true);
        // Windows re-raises the taskbar a moment after a non-foreground
        // full-screen window appears; re-stack once it has settled (same as
        // tv-app/main.js).
        for (final ms in const [800, 2500]) {
          Timer(Duration(milliseconds: ms), () async {
            if (!active.value) return;
            await windowManager.setAlwaysOnTop(false);
            await windowManager.setAlwaysOnTop(true);
          });
        }
      } catch (e) {
        _warn('taking the screen failed: $e');
      }
    } else {
      active.value = false;
      _keepDisplayAwake(false);
      _statusTimer?.cancel();
      _statusTimer = null;
      _castStatus = null;
      try {
        await windowManager.setAlwaysOnTop(false);
        await (_saved ?? const _SavedWindow.fallback()).restore();
      } catch (e) {
        _warn('giving the screen back failed: $e');
      }
      _saved = null;
    }
  }

  /// Set by main(): pause the app's own player before the TV takes the
  /// audio device (exclusive mode) and the screen.
  VoidCallback? onBeforeTakeover;

  // ── Remote control while a cast is up ─────────────────────────────────

  // One status poll at a time, aborted after 5 s; after 3 failures in a row
  // only every 5th tick (15 s) polls until the server answers again. Every
  // 3 s with no guard, a frozen server collected ~300 hung requests from
  // the TV PC alone (Dec 3, 2026).
  bool _statusInFlight = false;
  int _statusFails = 0;
  int _statusTick = 0;

  Future<void> _pollStatus() async {
    _statusTick++;
    if (_statusInFlight) return;
    if (_statusFails >= 3 && _statusTick % 5 != 0) return;
    _statusInFlight = true;
    try {
      final r = await withDeadline(const Duration(seconds: 5),
          () => appHttpClient.get(Uri.parse('${ApiService.baseUrl}/cast/status')));
      if (r.statusCode != 200) {
        _statusFails++;
        return;
      }
      _statusFails = 0;
      final all = jsonDecode(r.body);
      if (all is! Map) return;
      for (final e in all.entries) {
        if ('${e.key}'.toUpperCase() == _player.toUpperCase() && e.value is Map) {
          _castStatus = Map<String, dynamic>.from(e.value as Map);
          return;
        }
      }
    } catch (_) {
      _statusFails++; // next poll tries again (slower after 3 misses)
    } finally {
      _statusInFlight = false;
    }
  }

  /// A command meant for this device while a cast is up: run it on the cast.
  /// Returns false when TV mode isn't holding the screen (the caller then
  /// runs it locally as before). Anything that would start local playback
  /// is swallowed: the TV owns the audio device in exclusive mode, and a
  /// local player opening it is what crashed this app.
  Future<bool> handleCommand(String command, Map<String, dynamic> args) async {
    if (!isActive) return false;
    switch (command) {
      case 'play':
        if (_paused) await _cast('resume');
        break;
      case 'pause':
        if (!_paused) await _cast('pause');
        break;
      case 'toggle_play_pause':
        await _cast(_paused ? 'resume' : 'pause');
        break;
      case 'next':
        await _cast('next');
        break;
      case 'previous':
        await _cast('previous');
        break;
      case 'seek':
        final ms = args['position_ms'];
        await _cast('seek', {'position': (ms is num ? ms : 0) / 1000.0});
        break;
      case 'skip_by':
        final secs = args['seconds'];
        if (secs is num) await _cast('skip', {'seconds': secs});
        break;
      case 'chapter':
        await _cast('chapter', {
          'action': '${args['action'] ?? 'restart'}',
          if (args['number'] is num) 'number': args['number'],
        });
        break;
      default:
        _log('"$command" ignored while the TV is showing a cast');
    }
    return true;
  }

  /// One cast command at a time, in the order they came: rapid presses
  /// (three -10 s seeks) sent in parallel could land out of order.
  Future<void> _castChain = Future<void>.value();

  Future<void> _cast(String action, [Map<String, dynamic>? body]) {
    final next = _castChain.then((_) => _castNow(action, body));
    _castChain = next;
    return next;
  }

  Future<void> _castNow(String action, Map<String, dynamic>? body) async {
    try {
      final r = await appHttpClient
          .post(
            Uri.parse('${ApiService.baseUrl}/cast/$action'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'device': _player, ...?body}),
          )
          .timeout(const Duration(seconds: 20));
      _log('cast $action -> ${r.statusCode}');
      // Optimistic: the next mpv event confirms it.
      if (r.statusCode == 200 && action == 'pause') _paused = true;
      if (r.statusCode == 200 && action == 'resume') _paused = false;
      unawaited(_pollStatus());
    } catch (e) {
      _warn('cast $action failed: $e');
    }
  }

  /// What a controlling phone mirrors while the cast is up: the cast, not
  /// this app's idle player. Same keys as DeviceSyncService.onLocalStateChanged.
  Map<String, dynamic> remoteState() {
    final st = _castStatus;
    final np = st?['now_playing'] is Map
        ? Map<String, dynamic>.from(st!['now_playing'] as Map)
        : const <String, dynamic>{};
    final usePos = _mpvAvailable && !_idle;
    final pos = usePos ? _timePos : ((st?['position'] as num?)?.toDouble() ?? 0);
    final dur = _duration ?? (np['duration'] as num?)?.toDouble() ?? 0;
    final repeat = '${st?['repeat'] ?? 'off'}';
    return {
      'song_id': np['song_id'],
      'song_title': np['title'],
      'artist_name': np['artist'],
      'album_id': np['album_id'],
      'source_type': np['source_type'] ?? 'local',
      'source_name': st?['label'] ?? 'TV',
      'position_ms': (pos * 1000).round(),
      'duration_ms': (dur * 1000).round(),
      'is_playing': _mpvAvailable ? (!_paused && !_idle) : st?['player_state'] == 'PLAYING',
      'is_shuffled': st?['shuffled'] == true,
      'repeat_mode': const ['off', 'one', 'all'].contains(repeat) ? repeat : 'off',
      'is_buffering': _cacheWait,
      'speed': 1.0,
      'loop_a_ms': null,
      'loop_b_ms': null,
      'volume': 1.0,
    };
  }

  // ── Display sleep ─────────────────────────────────────────────────────

  void _keepDisplayAwake(bool on) {
    try {
      // ES_CONTINUOUS | ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED, or just
      // ES_CONTINUOUS to clear.
      _setThreadExecutionState(on ? 0x80000003 : 0x80000000);
    } catch (_) {}
  }

  /// App exit: stop mpv (a child process outlives the app on Windows).
  void stop() {
    _statusTimer?.cancel();
    _reloadTimer?.cancel();
    _mpv?.stop();
  }
}

/// Where the window was before the TV took it, so it goes back exactly.
class _SavedWindow {
  final bool fullScreen;
  final bool maximized;
  final bool minimized;
  final bool visible;
  final Rect? bounds;

  const _SavedWindow(this.fullScreen, this.maximized, this.minimized, this.visible, this.bounds);
  const _SavedWindow.fallback()
      : fullScreen = false,
        maximized = true,
        minimized = false,
        visible = true,
        bounds = null;

  static Future<_SavedWindow> capture() async => _SavedWindow(
        await windowManager.isFullScreen(),
        await windowManager.isMaximized(),
        await windowManager.isMinimized(),
        await windowManager.isVisible(),
        await windowManager.getBounds(),
      );

  Future<void> restore() async {
    if (!fullScreen) await windowManager.setFullScreen(false);
    if (maximized) {
      await windowManager.maximize();
    } else if (!fullScreen && bounds != null) {
      await windowManager.setBounds(bounds);
    }
    if (minimized) await windowManager.minimize();
    if (!visible) await windowManager.hide();
  }
}

/// The TV screen over the app while a cast is up. The app underneath stays
/// mounted (state kept) but stops painting and animating.
class TvModeLayer extends StatelessWidget {
  final Widget child;
  const TvModeLayer({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final tv = TvModeService.instance;
    if (!tv.enabled) return child;
    return ValueListenableBuilder<bool>(
      valueListenable: tv.active,
      builder: (context, on, _) => Stack(
        children: [
          Offstage(offstage: on, child: TickerMode(enabled: !on, child: child)),
          if (on && tv.ready.value)
            Positioned.fill(
              child: ColoredBox(
                color: Colors.black,
                child: LayoutBuilder(builder: (context, constraints) {
                  tv.fitZoom(constraints.biggest);
                  return Webview(tv.controller);
                }),
              ),
            ),
        ],
      ),
    );
  }
}

// ── mpv over its JSON IPC named pipe ─────────────────────────────────────
//
// Same mpv arguments as tv-app/mpv.js, on its own pipe name so it never
// meets NASRadio TV's mpv or the TV PC's movie mpv. The pipe is a plain Win32
// handle: the UI isolate writes commands and polls PeekNamedPipe every
// 25 ms, so a read never blocks and nothing needs a second thread.

const String _pipeName = r'\\.\pipe\nasradio-desktop-tv-mpv';
const List<String> _observed = ['pause', 'paused-for-cache', 'duration', 'time-pos', 'idle-active'];
const int _timePosEveryMs = 250;

class _MpvPipe {
  final String exe;
  final void Function(Map<String, dynamic>) onEvent;
  _MpvPipe(this.exe, this.onEvent);

  Process? _proc;
  int _handle = -1;
  Timer? _poll;
  bool _stopped = false;
  int _nextId = 1;
  int _lastTimePosAt = 0;
  final BytesBuilder _buf = BytesBuilder(copy: false);

  Future<void> start() async {
    await _killOrphans();
    await _spawn();
  }

  /// mpv started by an app that then crashed is still holding our pipe.
  Future<void> _killOrphans() async {
    try {
      await Process.run('powershell', [
        '-NoProfile', '-NonInteractive', '-Command',
        "Get-CimInstance Win32_Process -Filter \"Name='mpv.exe'\" | "
            "Where-Object { \$_.CommandLine -like '*nasradio-desktop-tv-mpv*' } | "
            'ForEach-Object { Stop-Process -Id \$_.ProcessId -Force }',
      ]).timeout(const Duration(seconds: 15));
    } catch (_) {}
  }

  Future<void> _spawn() async {
    if (_stopped) return;
    try {
      _proc = await Process.start(exe, const [
        '--no-config', '--idle=yes', '--no-video', '--force-window=no',
        '--audio-display=no', '--terminal=no', '--keep-open=no',
        '--input-ipc-server=$_pipeName',
        // the TV PC's movie mpv.conf audio, proven with the Denon:
        '--audio-exclusive=yes', '--audio-spdif=ac3,eac3,dts-hd,truehd',
        '--wasapi-exclusive-buffer=100000', '--audio-buffer=1.0',
        // Music: the source's own channel layout, no video sync delay.
        '--audio-channels=auto',
        '--cache=yes', '--demuxer-max-bytes=200MiB', '--network-timeout=30',
        // One file at a time: the backend sends a LOAD per track.
        '--gapless-audio=no',
      ]);
    } catch (e) {
      _warn('mpv failed to start: $e');
      Timer(const Duration(seconds: 10), _spawn);
      return;
    }
    final proc = _proc!;
    _log('mpv started pid ${proc.pid}');
    proc.stdout.drain<void>();
    proc.stderr.drain<void>();
    unawaited(proc.exitCode.then((code) {
      _log('mpv exited ($code)');
      if (identical(_proc, proc)) _proc = null;
      _closePipe();
      onEvent({'event': 'mpv-exit'});
      if (!_stopped) Timer(const Duration(seconds: 3), _spawn);
    }));
    _connect(0);
  }

  void _connect(int attempt) {
    if (_stopped || _proc == null) return;
    final name = _pipeName.toNativeUtf16();
    final h = _createFileW(name, 0xC0000000, 0, nullptr, 3, 0, 0); // RW, OPEN_EXISTING
    calloc.free(name);
    if (h == -1 || h == 0) {
      if (attempt < 100) Timer(const Duration(milliseconds: 100), () => _connect(attempt + 1));
      else _warn('mpv IPC pipe never appeared');
      return;
    }
    _handle = h;
    _buf.clear();
    for (var i = 0; i < _observed.length; i++) {
      send(['observe_property', i + 1, _observed[i]]);
    }
    _poll?.cancel();
    _poll = Timer.periodic(const Duration(milliseconds: 25), (_) => _read());
    _log('mpv IPC connected');
    onEvent({'event': 'mpv-ready'});
  }

  void _read() {
    if (_handle == -1) return;
    final avail = calloc<Uint32>();
    try {
      if (_peekNamedPipe(_handle, nullptr, 0, nullptr, avail, nullptr) == 0) {
        _closePipe(); // mpv went away; its exit handler restarts it
        return;
      }
      var n = avail.value;
      if (n == 0) return;
      if (n > 65536) n = 65536;
      final buf = calloc<Uint8>(n);
      final got = calloc<Uint32>();
      try {
        if (_readFile(_handle, buf, n, got, nullptr) == 0) return;
        _buf.add(Uint8List.fromList(buf.asTypedList(got.value)));
      } finally {
        calloc.free(buf);
        calloc.free(got);
      }
    } finally {
      calloc.free(avail);
    }
    _drainLines();
  }

  void _drainLines() {
    final bytes = _buf.takeBytes();
    var start = 0;
    for (var i = 0; i < bytes.length; i++) {
      if (bytes[i] != 10) continue;
      final line = utf8.decode(bytes.sublist(start, i), allowMalformed: true).trim();
      start = i + 1;
      if (line.isEmpty) continue;
      Map<String, dynamic> msg;
      try {
        msg = Map<String, dynamic>.from(jsonDecode(line) as Map);
      } catch (_) {
        continue;
      }
      if (msg['event'] == 'property-change' && msg['name'] == 'time-pos') {
        final now = DateTime.now().millisecondsSinceEpoch;
        if (now - _lastTimePosAt < _timePosEveryMs) continue;
        _lastTimePosAt = now;
      }
      if (msg['event'] != null) {
        onEvent(msg);
      } else if (msg['error'] != null && msg['error'] != 'success') {
        _warn('mpv command error: ${msg['error']}');
      }
    }
    if (start < bytes.length) _buf.add(bytes.sublist(start));
  }

  bool send(List<dynamic> command) {
    if (_handle == -1) return false;
    final data = utf8.encode('${jsonEncode({'command': command, 'request_id': _nextId++})}\n');
    final p = calloc<Uint8>(data.length);
    final wrote = calloc<Uint32>();
    try {
      p.asTypedList(data.length).setAll(0, data);
      var off = 0;
      while (off < data.length) {
        if (_writeFile(_handle, p + off, data.length - off, wrote, nullptr) == 0) {
          _closePipe();
          return false;
        }
        off += wrote.value;
      }
      return true;
    } finally {
      calloc.free(p);
      calloc.free(wrote);
    }
  }

  void _closePipe() {
    _poll?.cancel();
    _poll = null;
    if (_handle != -1) {
      _closeHandle(_handle);
      _handle = -1;
    }
  }

  void stop() {
    _stopped = true;
    send(['quit']);
    _closePipe();
    final p = _proc;
    if (p != null) Timer(const Duration(seconds: 1), () => p.kill());
  }
}

// ── kernel32 ─────────────────────────────────────────────────────────────

final DynamicLibrary _k32 = DynamicLibrary.open('kernel32.dll');

final int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int, int) _createFileW =
    _k32.lookupFunction<
        IntPtr Function(Pointer<Utf16>, Uint32, Uint32, Pointer<Void>, Uint32, Uint32, IntPtr),
        int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int, int)>('CreateFileW');

final int Function(int, Pointer<Void>, int, Pointer<Uint32>, Pointer<Uint32>, Pointer<Uint32>)
    _peekNamedPipe = _k32.lookupFunction<
        Int32 Function(IntPtr, Pointer<Void>, Uint32, Pointer<Uint32>, Pointer<Uint32>, Pointer<Uint32>),
        int Function(int, Pointer<Void>, int, Pointer<Uint32>, Pointer<Uint32>, Pointer<Uint32>)>(
    'PeekNamedPipe');

final int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Void>) _readFile =
    _k32.lookupFunction<
        Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>, Pointer<Void>),
        int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Void>)>('ReadFile');

final int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Void>) _writeFile =
    _k32.lookupFunction<
        Int32 Function(IntPtr, Pointer<Uint8>, Uint32, Pointer<Uint32>, Pointer<Void>),
        int Function(int, Pointer<Uint8>, int, Pointer<Uint32>, Pointer<Void>)>('WriteFile');

final int Function(int) _closeHandle =
    _k32.lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');

final int Function(int) _setThreadExecutionState =
    _k32.lookupFunction<Uint32 Function(Uint32), int Function(int)>('SetThreadExecutionState');

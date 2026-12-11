import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'api_service.dart';
import 'app_logger.dart';
import 'car_activity.dart';

/// Info about an available update
class UpdateInfo {
  final String version;
  final int buildNumber;
  final String changelog;
  final int sizeBytes;
  final String releasedAt;
  final String channel; // "beta" for beta-channel builds, else "stable"

  UpdateInfo({
    required this.version,
    required this.buildNumber,
    required this.changelog,
    required this.sizeBytes,
    required this.releasedAt,
    this.channel = 'stable',
  });

  bool get isBeta => channel == 'beta';
}

/// A download stopped on purpose (Cancel, or a background download backing
/// off). Its partial file stays on disk for a later resume.
class UpdateDownloadStopped implements Exception {
  UpdateDownloadStopped(this.reason);
  final String reason;
  @override
  String toString() => reason;
}

/// Handles checking, downloading, and applying app updates.
class UpdateService {
  UpdateService._();

  /// Check if a newer version is available on the server.
  /// Returns [UpdateInfo] if an update exists, null if up-to-date.
  /// "beta" in builds made by scripts/beta.ps1 (--dart-define=CHANNEL=beta);
  /// empty in public releases. Shown as a BETA chip in Settings.
  static const String channel = String.fromEnvironment('CHANNEL');
  static bool get isBeta => channel == 'beta';

  /// Ask the main screen to look for an update again (the home screen's
  /// refresh button, coming back to the app after a while). Until Nov 9 it
  /// only looked once, at start-up: an update needed a full close + reopen.
  static final ValueNotifier<int> recheck = ValueNotifier<int>(0);
  static DateTime? lastCheck;
  static void requestRecheck() => recheck.value++;

  static Future<UpdateInfo?> checkForUpdate() async {
    lastCheck = DateTime.now();
    final log = AppLogger.instance;
    try {
      // Fetch our own version FIRST so we can tell the server which build we're
      // on — it returns the cumulative changelog for every version between ours
      // and the latest (not just the newest section).
      final info = await PackageInfo.fromPlatform();
      final currentVersion = info.version; // e.g. "1.0.0"
      final currentBuild = int.tryParse(info.buildNumber) ?? 0;

      final response = await http.get(
        Uri.parse('${ApiService.baseHost}/api/update/check?since=$currentBuild'),
      ).timeout(const Duration(seconds: 10));

      if (response.statusCode != 200) return null;

      final data = jsonDecode(response.body);
      if (data['status'] != 'ok') return null;

      final serverVersion = data['version'] as String? ?? '0.0.0';
      final serverBuild = (data['build_number'] as num?)?.toInt() ?? 0;

      if (!_isNewer(serverVersion, serverBuild, currentVersion, currentBuild)) {
        log.info('App is up to date (v$currentVersion+$currentBuild)');
        return null;
      }

      final sizeKey = Platform.isWindows
          ? 'windows_size'
          : Platform.isLinux
              ? 'linux_size'
              : Platform.isMacOS
                  ? 'macos_size'
                  : 'android_size';
      // No build for this platform in this release (its size 0) = no update
      // here. Without this the Mac was offered the Android APK, and a Linux
      // machine would download the previous release's file and be offered
      // the "new" build forever (Dec 7, 2026: the dev PC's WSL broke and build
      // 242 shipped no Linux file).
      if ((Platform.isMacOS || Platform.isLinux || Platform.isWindows) &&
          ((data[sizeKey] as num?)?.toInt() ?? 0) == 0) {
        log.info('Update v$serverVersion+$serverBuild has no build for this platform; skipping');
        return null;
      }
      log.info(
        'Update available: v$serverVersion+$serverBuild '
        '(current: v$currentVersion+$currentBuild)',
      );

      return UpdateInfo(
        version: serverVersion,
        buildNumber: data['build_number'] ?? 0,
        changelog: data['changelog'] ?? '',
        sizeBytes: data[sizeKey] ?? 0,
        releasedAt: data['released_at'] ?? '',
        channel: data['channel'] as String? ?? 'stable',
      );
    } catch (e) {
      log.warning('Update check failed: $e');
      return null;
    }
  }

  /// Compare versions. Returns true if the server build is newer than the
  /// installed one. Semver is compared first; build number breaks ties when
  /// semver is equal (so 1.0.1+2 → 1.0.1+3 is treated as an update).
  static bool _isNewer(
    String serverVersion,
    int serverBuild,
    String currentVersion,
    int currentBuild,
  ) {
    // Leading digits of each part: "1.4.18-beta" must read as 1.4.18, not
    // 1.4.0 (int.tryParse("18-beta") is null, which hid the first beta).
    int part(String p) => int.tryParse(RegExp(r'^\d+').stringMatch(p) ?? '') ?? 0;
    final s = serverVersion.split('.').map(part).toList();
    final c = currentVersion.split('.').map(part).toList();
    while (s.length < 3) { s.add(0); }
    while (c.length < 3) { c.add(0); }
    for (var i = 0; i < 3; i++) {
      if (s[i] > c[i]) return true;
      if (s[i] < c[i]) return false;
    }
    return serverBuild > currentBuild;
  }

  // ---- Download state shared by the banner and the background prefetch ----
  //
  // Nov 16, 2026: a 96 MB beta over cellular in the truck took over a minute,
  // fought the music for the connection, and couldn't be cancelled. Now an
  // update is fetched in the background where it's fast (the home network,
  // or any connection that proves fast), never while the car is in use, and
  // a manual download has a Cancel. The partial file plus a small note of
  // which build it belongs to survive restarts, so every attempt resumes.

  /// Set when a finished download is on disk (the banner listens).
  static final ValueNotifier<String?> readyPath = ValueNotifier(null);
  static int _readyBuild = 0;
  static bool _downloading = false;
  static bool _stopRequested = false;

  /// A background download only keeps going off the home network at this
  /// speed or better (bytes/s, measured over ~5 s).
  static const int _minBackgroundRate = 1024 * 1024;

  /// The finished download for [build], if it's on disk.
  static String? readyFor(int build) =>
      build > 0 && _readyBuild == build ? readyPath.value : null;

  /// Stop the download in progress; its partial file stays for a resume.
  static void cancelDownload() {
    if (_downloading) _stopRequested = true;
  }

  static Future<void> _stopAndWait() async {
    if (!_downloading) return;
    _stopRequested = true;
    while (_downloading) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
  }

  static Future<(String, String)> _downloadTarget() async {
    final String ext;
    if (Platform.isWindows) {
      ext = '.zip';
    } else if (Platform.isLinux) {
      ext = '.tar.xz';
    } else if (Platform.isMacOS) {
      ext = '.zip';
    } else {
      ext = '.apk';
    }
    final dir = await getTemporaryDirectory();
    final filePath = '${dir.path}/nasradio-update$ext';
    return (filePath, '$filePath.json');
  }

  /// A download for [build] already complete on disk (from this run or an
  /// earlier one): its path, else null.
  static Future<String?> findReady(int build) async {
    if (build <= 0) return null;
    if (readyFor(build) != null) return readyPath.value;
    try {
      final (filePath, notePath) = await _downloadTarget();
      final note = File(notePath);
      final file = File(filePath);
      if (!await note.exists() || !await file.exists()) return null;
      final n = jsonDecode(await note.readAsString()) as Map<String, dynamic>;
      final total = (n['total'] as num?)?.toInt() ?? 0;
      if ((n['build'] as num?)?.toInt() == build && total > 0 && await file.length() == total) {
        _readyBuild = build;
        readyPath.value = filePath;
        return filePath;
      }
    } catch (_) {}
    return null;
  }

  /// Fetch [info]'s update in the background so it's ready to install. On
  /// the home network it runs to the end; elsewhere it only keeps going
  /// while the connection is fast; never while the car is in use. When it
  /// stops it just stops (logged), and the next try resumes from the
  /// partial file. Called after every update check that finds an update.
  static Future<void> prefetch(UpdateInfo info) async {
    final log = AppLogger.instance;
    if (_downloading || await findReady(info.buildNumber) != null) return;
    if (CarActivity.recent) {
      log.info('Update ${info.buildNumber} pre-download skipped: the car is in use');
      return;
    }
    try {
      await downloadUpdate(onProgress: (_) {}, build: info.buildNumber, background: true);
      log.info('Update ${info.buildNumber} pre-downloaded, ready to install');
    } on UpdateDownloadStopped catch (e) {
      log.info('Update ${info.buildNumber} pre-download paused: $e');
    } catch (e) {
      log.info('Update ${info.buildNumber} pre-download failed: $e');
    }
  }

  /// Download the update file for the current platform.
  /// Calls [onProgress] with 0.0..1.0 as bytes arrive.
  /// Returns the path to the downloaded file. [build] ties a partial file to
  /// its update so it can be resumed later; [background] = the quiet
  /// prefetch (backs off when slow or in the car). Throws
  /// [UpdateDownloadStopped] when cancelled or backed off.
  static Future<String> downloadUpdate({
    required void Function(double progress) onProgress,
    int build = 0,
    bool background = false,
  }) async {
    // A tap on Download takes over from a background prefetch (it resumes
    // the same partial file).
    if (!background) await _stopAndWait();
    if (_downloading) throw UpdateDownloadStopped('another download is running');
    _downloading = true;
    _stopRequested = false;
    try {
      return await _download(onProgress, build, background);
    } finally {
      _downloading = false;
      _stopRequested = false;
    }
  }

  static Future<String> _download(
      void Function(double progress) onProgress, int build, bool background) async {
    final log = AppLogger.instance;
    final ready = await findReady(build);
    if (ready != null) {
      onProgress(1.0);
      return ready;
    }
    // Backend serves the artifact slots by platform name.
    final String platform = Platform.isWindows
        ? 'windows'
        : Platform.isLinux
            ? 'linux'
            : Platform.isMacOS
                ? 'macos'
                : 'android';
    final uri = Uri.parse('${ApiService.baseHost}/api/update/download/$platform');
    final (filePath, notePath) = await _downloadTarget();
    final file = File(filePath);
    final note = File(notePath);

    // A partial file only resumes for the build it belongs to (the note
    // beside it); a partial of an older build is thrown away. The size kept
    // in memory belongs to one build too: a new build mid-session must not
    // resume (append its bytes to) the old one's partial file.
    if (build > 0 && build != _partialBuild) {
      _partialTotal = 0;
      _partialBuild = build;
    }
    if (_partialTotal == 0 && build > 0) {
      try {
        if (await note.exists()) {
          final n = jsonDecode(await note.readAsString()) as Map<String, dynamic>;
          if ((n['build'] as num?)?.toInt() == build) {
            _partialTotal = (n['total'] as num?)?.toInt() ?? 0;
          } else {
            if (await file.exists()) await file.delete();
            await note.delete();
          }
        }
      } catch (_) {}
    }

    // Android drops an app's connection when it goes to the background, so a
    // cut is normal, not fatal: resume with an HTTP Range request from what's
    // already on disk (the server answers 206), retrying for ~2 minutes. The
    // partial file survives a failure, so the banner's Retry resumes too.
    // The quiet background prefetch gives up sooner: it tries again later.
    final maxAttempts = background ? 3 : 24;
    Object? lastError;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      var have = (_partialTotal > 0 && await file.exists()) ? await file.length() : 0;
      final request = http.Request('GET', uri);
      if (have > 0) request.headers['Range'] = 'bytes=$have-';
      final client = http.Client();
      try {
        final response = await client.send(request).timeout(const Duration(seconds: 20));
        if (response.statusCode == 200) {
          have = 0; // server sent the whole file: start over
          _partialTotal = response.contentLength ?? 0;
        } else if (response.statusCode == 416) {
          _partialTotal = 0; // our partial doesn't fit this file any more
          if (await file.exists()) await file.delete();
          continue;
        } else if (response.statusCode != 206) {
          throw Exception('HTTP ${response.statusCode}');
        } else {
          // Resuming: the file on the server must be the one we started
          // (same total size), else the halves would be two different files
          // (a rebuild can keep its build number).
          final range = response.headers['content-range'] ?? '';
          final serverTotal = int.tryParse(range.split('/').last) ?? 0;
          if (serverTotal != _partialTotal) {
            log.info('Update file changed on the server ($range, expected '
                'total $_partialTotal): starting over');
            await response.stream.drain<void>().catchError((_) {});
            _partialTotal = 0;
            if (await file.exists()) await file.delete();
            continue;
          }
        }
        final total = _partialTotal;
        if (build > 0 && total > 0) {
          await note.writeAsString(jsonEncode({'build': build, 'total': total}));
        }

        final sink = file.openWrite(mode: have > 0 ? FileMode.append : FileMode.write);
        var received = have;
        // Background speed check, off the home network only: bytes over the
        // last ~5 s.
        var windowStart = DateTime.now();
        var windowBytes = 0;
        try {
          // A backgrounded app's socket can stall instead of erroring.
          await for (final chunk in response.stream.timeout(const Duration(seconds: 30))) {
            sink.add(chunk);
            received += chunk.length;
            if (total > 0) onProgress(received / total);
            if (_stopRequested) throw UpdateDownloadStopped('cancelled');
            if (background) {
              if (CarActivity.recent) throw UpdateDownloadStopped('the car is in use');
              windowBytes += chunk.length;
              final secs = DateTime.now().difference(windowStart).inMilliseconds / 1000;
              if (secs >= 5) {
                final rate = windowBytes / secs;
                if (!ApiService.isOnLan && rate < _minBackgroundRate) {
                  throw UpdateDownloadStopped(
                      'slow connection (${(rate / 1024).round()} KB/s)');
                }
                windowStart = DateTime.now();
                windowBytes = 0;
              }
            }
          }
        } finally {
          await sink.close();
        }
        if (total > 0 && received < total) {
          throw Exception('connection closed at $received of $total bytes');
        }

        _partialTotal = 0;
        log.info('Update downloaded${background ? ' in the background' : ''}: $filePath '
            '(${(received / 1024 / 1024).toStringAsFixed(1)} MB)');
        if (build > 0) {
          _readyBuild = build;
          readyPath.value = filePath;
        }
        return filePath;
      } on UpdateDownloadStopped catch (e) {
        log.info('Update download stopped at ${await file.exists() ? await file.length() : 0} bytes: $e');
        rethrow;
      } catch (e) {
        lastError = e;
        log.warning('Update download interrupted (attempt $attempt/$maxAttempts): $e');
        if (attempt < maxAttempts) await Future.delayed(const Duration(seconds: 5));
      } finally {
        client.close();
      }
    }
    log.error('Update download failed: $lastError');
    throw lastError ?? Exception('Update download failed');
  }

  /// Size of the update file being downloaded; non-zero while a partial file
  /// on disk can be resumed.
  static int _partialTotal = 0;
  static int _partialBuild = 0;

  /// Apply the downloaded update.
  /// - Android: opens the APK with the system installer
  /// - Windows: extracts zip, writes update script, launches it, exits app
  /// - macOS: script swaps the new NASRadio.app into place, relaunches
  static Future<void> applyUpdate(String filePath) async {
    final log = AppLogger.instance;

    if (Platform.isAndroid) {
      log.info('Opening APK installer...');
      await OpenFilex.open(filePath);
    } else if (Platform.isWindows) {
      await _applyWindowsUpdate(filePath);
    } else if (Platform.isLinux) {
      await _applyLinuxUpdate(filePath);
    } else if (Platform.isMacOS) {
      await _applyMacUpdate(filePath);
    }
  }

  /// Windows-specific update: extract zip, write batch script, relaunch.
  ///
  /// The hard part of a Windows in-place update is overwriting the
  /// running .exe and its locked DLLs. Windows holds an exclusive
  /// lock on a running executable, so any copy attempt before the
  /// process has fully released its handles silently skips those
  /// files — and the restart launches the OLD binary unchanged
  /// (which is exactly the "update banner stays after install" bug
  /// simpson1045 was hitting).
  ///
  /// The old script used `xcopy /Y` with a 2-second `timeout` before
  /// the copy. That was too short on a typical desktop with audio
  /// services + several Flutter plugin DLLs to tear down, and
  /// xcopy's exit code doesn't reliably surface "couldn't open
  /// destination" — it returned 0 and the restart launched the
  /// stale build. Replaced with `robocopy /R:30 /W:1` (30 retries,
  /// 1s wait — handles transient locks for up to 30s), a longer
  /// initial wait, and a log file so the next "update didn't take"
  /// can be diagnosed by looking at %TEMP%\\nasradio-update.log.
  static Future<void> _applyWindowsUpdate(String zipPath) async {
    final log = AppLogger.instance;

    final exePath = Platform.resolvedExecutable;
    final installDir = File(exePath).parent.path;
    final tempDir = (await getTemporaryDirectory()).path;
    final extractDir = '$tempDir\\nasradio-update-extracted';

    log.info('Extracting update to $extractDir');

    // Extract zip
    final zipBytes = await File(zipPath).readAsBytes();
    final archive = ZipDecoder().decodeBytes(zipBytes);

    final extractDirObj = Directory(extractDir);
    if (await extractDirObj.exists()) {
      await extractDirObj.delete(recursive: true);
    }
    await extractDirObj.create(recursive: true);

    for (final file in archive) {
      final outPath = '$extractDir\\${file.name}';
      if (file.isFile) {
        final outFile = File(outPath);
        await outFile.parent.create(recursive: true);
        await outFile.writeAsBytes(file.content as List<int>);
      } else {
        await Directory(outPath).create(recursive: true);
      }
    }

    // Write update batch script.
    //
    // robocopy notes:
    //   /E  — copy subdirs including empty
    //   /NFL /NDL /NP — suppress per-file/dir/percent spam in the log
    //   /R:30 /W:1 — 30 retries with 1s between (handles "running
    //                exe still has the .exe file locked" by simply
    //                waiting it out; total worst-case wait ~30s)
    //   /XF nasradio-update.bat nasradio-update.log — don't try to
    //                copy our own running script/log over itself
    // robocopy exit codes 0..7 are success (0=nothing copied, 1=files
    // copied OK, 2-7=harmless extras); 8+ are real errors. The bat
    // checks `if errorlevel 8` so a partial-failure surfaces.
    final batPath = '$tempDir\\nasradio-update.bat';
    final logPath = '$tempDir\\nasradio-update.log';
    final exeName = File(exePath).uri.pathSegments.last;
    final batContent = '''@echo off
setlocal enabledelayedexpansion
echo === NASRadio update started at %DATE% %TIME% === > "$logPath"
echo Updating NASRadio...
echo Waiting for nasradio.exe to fully exit and release file locks...
echo Wait phase starting >> "$logPath"
REM Poll for the process exiting. tasklist is cheap (~10ms) and lets
REM us proceed the instant the lock is released instead of guessing
REM with a fixed sleep. Cap at 30s so a wedged process can't hang
REM the update forever.
set /a _waited=0
:wait_for_exit
tasklist /FI "IMAGENAME eq $exeName" 2>nul | find /I "$exeName" >nul
if errorlevel 1 goto exit_done
if !_waited! GEQ 30 goto exit_timeout
timeout /t 1 /nobreak >nul
set /a _waited+=1
goto wait_for_exit
:exit_timeout
echo WARN: $exeName still running after 30s, attempting copy anyway >> "$logPath"
:exit_done
echo Exit-wait done after !_waited!s >> "$logPath"

echo Copying new files from "$extractDir" to "$installDir" ...
echo robocopy starting >> "$logPath"
robocopy "$extractDir" "$installDir" /E /NFL /NDL /NP /R:30 /W:1 ^
  /XF "nasradio-update.bat" "nasradio-update.log" >> "$logPath" 2>&1
set _rc=!errorlevel!
echo robocopy exit code: !_rc! >> "$logPath"

REM robocopy: 0..7 success, 8+ failure.
if !_rc! GEQ 8 (
  echo === UPDATE FAILED — see "$logPath" === >> "$logPath"
  echo NASRadio update FAILED — see "$logPath" for details.
  echo Press any key to close...
  pause >nul
  goto cleanup
)

echo === UPDATE OK === >> "$logPath"
echo Launching updated NASRadio...
start "" "$installDir\\$exeName"

:cleanup
rmdir /S /Q "$extractDir" 2>nul
REM Intentionally NOT deleting "$logPath" — kept so the user can
REM inspect the most recent update attempt if anything looked off.
del "$batPath"
''';

    await File(batPath).writeAsString(batContent);
    log.info('Launching update script and exiting (log: $logPath)...');

    // Launch the batch script through `start` so it gets a REAL console.
    // ProcessStartMode.detached spawns cmd console-less, and in that
    // state the script's `tasklist | find` pipeline wedges forever —
    // find never sees EOF, the window sits empty until the user
    // Ctrl+C's it (which killed find, faked "app exited", and let the
    // update proceed — the bug every desktop update showed for months).
    // `start` allocates a fresh console: pipelines work, the user can
    // actually see the progress echoes, and the window closes itself.
    await Process.start(
      'cmd',
      ['/c', 'start', 'NASRadio Update', 'cmd', '/c', batPath],
      mode: ProcessStartMode.detached,
    );
    exit(0);
  }

  /// Linux-specific update: extract tar.xz, write bash script, relaunch.
  ///
  /// Linux is simpler than Windows here because you CAN overwrite a
  /// running ELF (the kernel keeps the old inode for the running
  /// process via the still-open exec fd; the new file just replaces
  /// the dirent). So we don't need a "wait for handles to release"
  /// dance — we can swap in new files immediately, then restart.
  ///
  /// One catch: the artifact ships as `bundle/frontend` + `data/` +
  /// `lib/`. The user's running install lives at
  /// `Platform.resolvedExecutable`'s parent dir (e.g. ~/Apps/NASRadio/).
  /// The tar.xz top-level layout depends on release-linux.sh: we
  /// expect the script to package the bundle's CONTENTS without a
  /// wrapping directory, so extracting straight into the install dir
  /// drops files at the right place. Verified against the
  /// release-linux.sh in backend/release-linux.sh.
  static Future<void> _applyLinuxUpdate(String archivePath) async {
    final log = AppLogger.instance;

    final exePath = Platform.resolvedExecutable;
    final installDir = File(exePath).parent.path;
    final tempDir = (await getTemporaryDirectory()).path;
    final extractDir = '$tempDir/nasradio-update-extracted';
    final scriptPath = '$tempDir/nasradio-update.sh';
    final logPath = '$tempDir/nasradio-update.log';
    final exeName = File(exePath).uri.pathSegments.last;

    // Stage the extract dir cleanly. We invoke `tar` from the script
    // (not here) so a partial-extract from a prior failed update is
    // wiped first.
    log.info('Staging Linux update; extract → $extractDir, install → $installDir');

    // Write the update script. Uses `cp -a` (preserve attributes,
    // recursive) rather than `mv` so a copy-into-existing-dir layout
    // works cleanly with both first-install AND subsequent updates
    // (mv would fail on non-empty subdirs without --backup-and-replace
    // gymnastics). Bash is more tolerant of timing than the Windows
    // equivalent here — the running process can be replaced
    // mid-flight.
    final scriptContent = '''#!/bin/bash
# Auto-generated by NASRadio update_service.dart Linux branch.
# Drops the new artifact onto the existing install, relaunches.
set -u
exec > "$logPath" 2>&1
echo "=== NASRadio update started at \$(date) ==="

# Wait briefly for the previous nasradio process to exit. Not strictly
# required (overwriting a running ELF is legal on Linux) but it gives
# the audio service / GUI a clean shutdown before we restart it.
for i in 1 2 3 4 5; do
  if ! pgrep -x "$exeName" >/dev/null 2>&1; then break; fi
  echo "Waiting for $exeName to exit (attempt \$i)..."
  sleep 1
done

# Wipe + recreate extract dir, untar into it.
echo "Cleaning extract dir..."
rm -rf "$extractDir"
mkdir -p "$extractDir"

echo "Extracting $archivePath..."
tar -xJf "$archivePath" -C "$extractDir"
if [ \$? -ne 0 ]; then
  echo "=== TAR EXTRACT FAILED ==="
  echo "NASRadio update failed during extract. See $logPath" >&2
  exit 1
fi

# Copy contents into install dir. The tar is packaged
# bundle-contents-at-root (no enclosing directory), so a plain `cp -a
# */ <dest>/` works AND a wildcard match catches dotfiles via `.*` is
# not needed (Flutter bundles don't ship dotfiles).
echo "Copying new files to $installDir..."
cp -a "$extractDir"/* "$installDir"/
if [ \$? -ne 0 ]; then
  echo "=== COPY FAILED ==="
  echo "NASRadio update failed during copy. See $logPath" >&2
  exit 1
fi

# Cleanup
rm -rf "$extractDir"
echo "=== UPDATE OK at \$(date) ==="

# Relaunch detached so this script can exit cleanly.
nohup "$installDir/$exeName" </dev/null >/dev/null 2>&1 &
disown

# Self-delete on the way out — script lives in /tmp anyway but no
# point leaving stale copies.
rm -f "$scriptPath"
exit 0
''';

    await File(scriptPath).writeAsString(scriptContent);
    // chmod +x so bash can run it directly.
    await Process.run('chmod', ['+x', scriptPath]);
    log.info('Launching update script and exiting (log: $logPath)...');

    // Launch detached and exit. nohup ensures the script keeps running
    // after our process dies; ProcessStartMode.detached makes Dart not
    // wait for the child.
    await Process.start(
      'bash',
      [scriptPath],
      mode: ProcessStartMode.detached,
    );
    exit(0);
  }

  /// macOS: swap the whole NASRadio.app bundle and relaunch.
  ///
  /// The zip holds one NASRadio.app (made with `ditto -c -k --keepParent`).
  /// It is extracted with `ditto`, not the Dart archive package, because a
  /// Mac app's frameworks are full of symlinks that a plain unzip flattens,
  /// which breaks the code signature and the app won't launch. The script
  /// waits for this process to exit, moves the running bundle aside to
  /// `.old`, moves the new one in, and only removes `.old` once the new app
  /// has launched; on any failure it puts the old bundle back. This needs the
  /// App Sandbox off (a sandboxed app can't touch /Applications).
  /// Log: $TMPDIR/nasradio-update.log.
  static Future<void> _applyMacUpdate(String zipPath) async {
    final log = AppLogger.instance;

    // .../NASRadio.app/Contents/MacOS/NASRadio -> .../NASRadio.app
    final appPath = File(Platform.resolvedExecutable).parent.parent.parent.path;
    if (!appPath.endsWith('.app')) {
      throw Exception('Not running from an .app bundle ($appPath)');
    }
    final tempDir = (await getTemporaryDirectory()).path;
    final extractDir = '$tempDir/nasradio-update-extracted';
    final scriptPath = '$tempDir/nasradio-update.sh';
    final logPath = '$tempDir/nasradio-update.log';

    log.info('Staging macOS update; $zipPath -> $appPath');

    final scriptContent = '''#!/bin/bash
# Auto-generated by NASRadio update_service.dart macOS branch.
set -u
exec > "$logPath" 2>&1
echo "=== NASRadio macOS update started at \$(date) ==="
APP="$appPath"
OLD="$appPath.old"

# Wait (up to 30 s) for the running app to quit.
for i in \$(seq 1 60); do
  kill -0 $pid 2>/dev/null || break
  sleep 0.5
done

rm -rf "$extractDir"
mkdir -p "$extractDir"
if ! ditto -x -k "$zipPath" "$extractDir"; then
  echo "=== EXTRACT FAILED ==="; open "\$APP"; exit 1
fi
NEW=\$(find "$extractDir" -maxdepth 1 -name "*.app" | head -n 1)
if [ -z "\$NEW" ]; then
  echo "=== NO .app IN ZIP ==="; open "\$APP"; exit 1
fi

rm -rf "\$OLD"
if ! mv "\$APP" "\$OLD"; then
  echo "=== COULD NOT MOVE OLD APP ASIDE ==="; open "\$APP"; exit 1
fi
if ! mv "\$NEW" "\$APP"; then
  echo "=== COULD NOT INSTALL NEW APP; restoring ==="
  mv "\$OLD" "\$APP"; open "\$APP"; exit 1
fi
xattr -dr com.apple.quarantine "\$APP" 2>/dev/null

if open "\$APP"; then
  echo "=== UPDATE OK at \$(date) ==="
  rm -rf "\$OLD" "$extractDir" "$zipPath"
else
  echo "=== NEW APP FAILED TO LAUNCH; restoring ==="
  rm -rf "\$APP"; mv "\$OLD" "\$APP"; open "\$APP"
fi
rm -f "$scriptPath"
exit 0
''';

    await File(scriptPath).writeAsString(scriptContent);
    await Process.run('chmod', ['+x', scriptPath]);
    log.info('Launching update script and exiting (log: $logPath)...');
    await Process.start('/bin/bash', [scriptPath], mode: ProcessStartMode.detached);
    exit(0);
  }
}

import 'dart:io' show Platform;

import 'package:flutter/material.dart';

import '../screens/alarms_screen.dart';
import '../screens/audiobooks_screen.dart';
import '../screens/downloads_screen.dart';
import '../screens/import_queue_screen.dart';
import '../screens/main_navigation_screen.dart';
import '../screens/podcast_discovery_screen.dart';
import '../screens/prowlarr_search_screen.dart';
import '../screens/spotify_history_screen.dart';
import '../screens/stations_screen.dart';
import '../services/alarm_service.dart';
import '../services/api_service.dart';
import '../services/audio_player_service.dart';
import 'settings_dialog.dart';

/// Phone only (Dec 2026): a ☰ slide-out menu for Settings and the screens
/// that otherwise only live behind the Home chips. The bottom bar keeps its
/// six tabs; desktop keeps Settings in the left rail.
bool get isPhone => Platform.isAndroid || Platform.isIOS;

/// AppBar `leading` for the main tab screens: ☰ on a phone at a tab's root,
/// the normal back arrow anywhere it can go back, nothing on desktop.
Widget? phoneMenuLeading(BuildContext context) {
  if (!isPhone) return null;
  if (Navigator.of(context).canPop()) return const BackButton();
  return IconButton(
    icon: const Icon(Icons.menu),
    tooltip: 'Menu',
    onPressed: () => MainNavigationScreenState.openMenu?.call(),
  );
}

class PhoneMenuDrawer extends StatelessWidget {
  final AudioPlayerService audioPlayerService;

  const PhoneMenuDrawer({super.key, required this.audioPlayerService});

  void _open(BuildContext context, WidgetBuilder builder) {
    Navigator.of(context).pop(); // close the drawer
    final route = MaterialPageRoute(builder: builder);
    final push = MainNavigationScreenState.pushInCurrentTab;
    if (push != null) {
      push(route);
    } else {
      Navigator.of(context).push(route);
    }
  }

  Widget _item(BuildContext context, IconData icon, Color color, String label,
      WidgetBuilder builder) {
    return ListTile(
      leading: Icon(icon, color: color),
      title: Text(label, style: const TextStyle(color: Colors.white)),
      onTap: () => _open(context, builder),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = audioPlayerService;
    return Drawer(
      backgroundColor: const Color(0xFF0d1b2a),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 20, 20, 12),
              child: Text(
                'NASRadio',
                style: TextStyle(
                  color: Color(0xFF00d4ff),
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            Expanded(
              child: ListView(
                padding: EdgeInsets.zero,
                children: [
                  if (AlarmService.instance.supported)
                    _item(context, Icons.alarm, const Color(0xFFFFB74D), 'Alarms',
                        (_) => const AlarmsScreen()),
                  _item(context, Icons.menu_book, const Color(0xFFBA68C8), 'Audiobooks',
                      (_) => Scaffold(
                            backgroundColor: const Color(0xFF0a1929),
                            appBar: AppBar(
                              title: const Text('Audiobooks'),
                              backgroundColor: const Color(0xFF0d1b2a),
                            ),
                            body: AudiobooksScreen(audioPlayerService: p),
                          )),
                  _item(context, Icons.podcasts, const Color(0xFF9575CD), 'Podcasts',
                      (_) => PodcastDiscoveryScreen(audioPlayerService: p)),
                  _item(context, Icons.radio, const Color(0xFF4DB6AC), 'Stations',
                      (_) => StationsScreen(audioPlayerService: p)),
                  _item(context, Icons.travel_explore, const Color(0xFF64B5F6), 'Get Music',
                      (_) => ProwlarrSearchScreen(audioPlayerService: p)),
                  _item(context, Icons.move_to_inbox, const Color(0xFF81C784), 'Import',
                      (_) => ImportQueueScreen(audioPlayerService: p)),
                  _item(context, Icons.download, const Color(0xFF4FC3F7), 'Downloads',
                      (_) => DownloadsScreen(audioPlayerService: p)),
                  _item(context, Icons.history, const Color(0xFF1DB954), 'Spotify history',
                      (_) => SpotifyHistoryScreen(audioPlayerService: p)),
                ],
              ),
            ),
            const Divider(color: Colors.white12, height: 1),
            _item(
              context,
              Icons.settings,
              Colors.white70,
              'Settings',
              (_) => Scaffold(
                backgroundColor: const Color(0xFF0d1b2a),
                body: SafeArea(
                  child: Column(
                    children: [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: BackButton(color: Colors.white70),
                      ),
                      Expanded(
                        child: SettingsDialog(
                          apiService: ApiService(),
                          onRescanComplete: () {},
                          audioPlayerService: p,
                          asPage: true,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}

// Phase 0 spike: proves the desktop YouTube provider and playback engine run on a phone,
// in the background, with lock-screen controls. Throwaway UI; not the real app.
import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile/src/rust/api/player.dart' as engine;
import 'package:mobile/src/rust/frb_generated.dart';
import 'package:path_provider/path_provider.dart';

late final SpikeHandler handler;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  if (!Platform.isIOS && !Platform.isAndroid) {
    // The lock-screen and audio-session plugins only exist on phones; Linux is the dev loop.
    handler = SpikeHandler();
    runApp(const SpikeApp());
    return;
  }
  final session = await AudioSession.instance;
  await session.configure(const AudioSessionConfiguration.music());
  handler = await AudioService.init(
    builder: SpikeHandler.new,
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'app.sonora.playback',
      androidNotificationChannelName: 'Playback',
      androidNotificationOngoing: true,
    ),
  );
  runApp(const SpikeApp());
}

/// Mirrors engine events into audio_service so the lock screen and Control Center follow.
class SpikeHandler extends BaseAudioHandler {
  final log = ValueNotifier<List<String>>([]);
  final positionMs = ValueNotifier<int>(0);
  final lengthMs = ValueNotifier<int>(0);
  final status = ValueNotifier<String>('starting');

  void onEngine(engine.EngineEvent event) {
    final at = event.positionMs.toInt();
    switch (event.kind) {
      case 'position' || 'seeked':
        positionMs.value = at;
      case 'length':
        lengthMs.value = at;
        final item = mediaItem.value;
        if (item != null) mediaItem.add(item.copyWith(duration: Duration(milliseconds: at)));
      default:
        status.value = event.kind;
        log.value = [...log.value.take(40), '${event.kind} ${event.trackId ?? ''} $at'];
    }
    final playing = event.kind == 'playing' || (event.kind == 'position' && playbackState.value.playing);
    playbackState.add(playbackState.value.copyWith(
      playing: event.kind == 'paused' || event.kind == 'ended' ? false : playing || playbackState.value.playing && event.kind != 'loading',
      processingState: switch (event.kind) {
        'loading' => AudioProcessingState.loading,
        'ended' => AudioProcessingState.completed,
        _ => AudioProcessingState.ready,
      },
      updatePosition: Duration(milliseconds: positionMs.value),
      controls: [MediaControl.pause, MediaControl.play],
      systemActions: const {MediaAction.seek},
    ));
  }

  Future<void> playItem(engine.TrackItem track) async {
    mediaItem.add(MediaItem(
      id: track.id,
      title: track.title,
      artist: track.artist,
      album: track.album,
      duration: Duration(milliseconds: track.durationMs.toInt()),
      artUri: track.cover == null ? null : Uri.parse(track.cover!),
    ));
    if (Platform.isIOS || Platform.isAndroid) await (await AudioSession.instance).setActive(true);
    await engine.playTrack(id: track.id);
  }

  @override
  Future<void> play() => engine.resume();
  @override
  Future<void> pause() => engine.pause();
  @override
  Future<void> seek(Duration position) => engine.seek(positionMs: BigInt.from(position.inMilliseconds));
}

class SpikeApp extends StatelessWidget {
  const SpikeApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Sonora',
        theme: ThemeData(brightness: Brightness.dark, colorSchemeSeed: const Color(0xFF7C6CF2)),
        home: const SpikeScreen(),
      );
}

class SpikeScreen extends StatefulWidget {
  const SpikeScreen({super.key});

  @override
  State<SpikeScreen> createState() => _SpikeScreenState();
}

class _SpikeScreenState extends State<SpikeScreen> {
  final query = TextEditingController();
  List<engine.TrackItem> results = [];
  String? error;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final data = await getApplicationSupportDirectory();
      final cache = await getApplicationCacheDirectory();
      final stream = engine.start(dataDir: data.path, cacheDir: cache.path);
      stream.listen(handler.onEngine, onError: (Object e) => setState(() => error = '$e'));
      // `start` reports readiness as its first status; poll the engine until it answers.
      handler.status.value = 'ready';
      Timer.periodic(const Duration(seconds: 2), (_) => _answerPoToken());
    } catch (e) {
      setState(() => error = 'start: $e');
    }
  }

  /// Phase 0 reports token asks rather than minting; it tells us whether minting is needed.
  void _answerPoToken() {
    final wanted = engine.poTokenWanted();
    if (wanted == null) return;
    handler.log.value = [...handler.log.value, 'po-token wanted for $wanted (not minted in spike)'];
    engine.supplyPoToken(binding: wanted, token: null);
  }

  Future<void> _search() async {
    setState(() => busy = true);
    try {
      final found = await engine.search(query: query.text);
      setState(() {
        results = found;
        error = null;
      });
    } catch (e) {
      setState(() => error = 'search: $e');
    } finally {
      setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Sonora · phase 0')),
        body: Column(children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              controller: query,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _search(),
              decoration: const InputDecoration(hintText: 'Search YouTube Music', border: OutlineInputBorder()),
            ),
          ),
          if (busy) const LinearProgressIndicator(),
          if (error != null) Padding(padding: const EdgeInsets.all(8), child: Text(error!, style: const TextStyle(color: Colors.redAccent))),
          Expanded(
            child: ListView(children: [
              for (final track in results)
                ListTile(
                  leading: track.cover == null ? null : Image.network(track.cover!, width: 48, height: 48, fit: BoxFit.cover),
                  title: Text(track.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(track.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () => handler.playItem(track),
                ),
            ]),
          ),
          const _Transport(),
          SizedBox(
            height: 120,
            child: ValueListenableBuilder(
              valueListenable: handler.log,
              builder: (_, lines, _) => ListView(
                reverse: true,
                padding: const EdgeInsets.all(8),
                children: [for (final line in lines.reversed) Text(line, style: const TextStyle(fontSize: 11, fontFamily: 'monospace'))],
              ),
            ),
          ),
        ]),
      );
}

class _Transport extends StatelessWidget {
  const _Transport();

  @override
  Widget build(BuildContext context) => StreamBuilder(
        stream: handler.mediaItem,
        builder: (context, item) => ListTile(
          title: Text(item.data?.title ?? 'Nothing playing'),
          subtitle: ValueListenableBuilder(
            valueListenable: handler.positionMs,
            builder: (_, ms, _) => ValueListenableBuilder(
              valueListenable: handler.status,
              builder: (_, status, _) => Text('$status · ${(ms / 1000).toStringAsFixed(1)}s'),
            ),
          ),
          trailing: StreamBuilder(
            stream: handler.playbackState,
            builder: (context, state) => IconButton(
              icon: Icon(state.data?.playing == true ? Icons.pause : Icons.play_arrow),
              onPressed: () => state.data?.playing == true ? handler.pause() : handler.play(),
            ),
          ),
        ),
      );
}

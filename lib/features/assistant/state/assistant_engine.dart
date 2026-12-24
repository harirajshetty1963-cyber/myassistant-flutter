import 'dart:async';
import 'dart:io';

// material re-exports foundation, and carries MaterialPageRoute /
// WidgetBuilder for opening the app's own screens by voice.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../../core/store_build.dart';
import '../../home/quick_app_store.dart';
import '../../home/ride_strip.dart';
import '../../home/order_strip.dart';
import '../../home/inbox_triage_card.dart';
import '../../../widgets/slot_picker_sheet.dart';
import 'contact_pick.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../jyotish/jyotish_screen.dart';
import '../../../ai/phone_voice.dart';
import '../../../ai/assistant_role.dart';
import '../../../ai/brain.dart';
import '../../../ai/listen.dart';
import '../../../ai/live_voice.dart';
import '../../../ai/model_port.dart';
import '../../../ai/speech.dart' show SpeechEngine;
import '../../../ai/types.dart' show AgentTurn, AiToolSpec;
import '../../../core/log.dart';
// Screens and settings reachable BY VOICE (open_app_screen / set_theme).
import '../../../services/avatar_message_service.dart';
import '../../../services/notification_service.dart';
import '../../../design/motion.dart' show showAppDialog;
import '../../../design/theme_controller.dart';
import '../../../shell/home_shell.dart';
import '../../../screens/connect/assistant_call_screen.dart';
import '../../../screens/documents_screen.dart';
import '../../../screens/phone/call_notes_screen.dart';
import '../../../screens/reminders_screen.dart';
import '../../../screens/business_card_flow.dart';
import '../../../screens/meetings/meeting_recorder_screen.dart';
import '../../../screens/clients_screen.dart';
import '../../../screens/stocks_screen.dart';
import '../../../screens/diagnostics_screen.dart';
import '../../../screens/mcp_servers_screen.dart';
import '../../../screens/news_screen.dart';
import '../../../screens/calendar_screen.dart';
import '../../../screens/focus_screen.dart';
import '../../../screens/avatar_identity_screen.dart';
import '../../../screens/connected_apps_screen.dart';
import '../../../screens/shortcuts_screen.dart';
import '../../../services/voice_choice.dart';
import '../../../services/screen_agent.dart';
import '../../../screens/voice_picker_screen.dart';
import '../../../models/shortcut.dart';
import '../../../services/shortcut_runner.dart';
import '../../../services/turn_audio_uploader.dart';
import '../../../models/user_document.dart';
import '../../../models/vision_result.dart';
import '../../../models/news_item.dart';
import '../../../models/schedule_item.dart';
import '../../../services/api_service.dart';
import '../../../services/audio/mic_stream.dart' show BargeInWatch;
import '../../../services/audio/pcm_player.dart';
import '../../../services/greeting_voice.dart';
import '../../../services/document_events.dart';
import '../../../services/device_control_service.dart';
import '../../../services/sms_service.dart';
import '../widgets/action_cards.dart' show shareDocumentFile;
import '../../../services/app_feedback.dart';
import '../../../services/auth_service.dart';
import '../../../services/overlay_bridge.dart';
import '../../../services/app_update_service.dart';
import '../../../services/assistant_identity.dart';
import '../../../services/call_history.dart';
import '../../../services/call_service.dart';
import '../../../services/location_service.dart';
import '../../../services/missed_calls_service.dart';
import '../../../services/phone_calendar.dart';
import '../../../services/phone_state_guard.dart';
import '../../../services/brief_service.dart';
import '../../../services/contacts_sync_service.dart';
import '../../draft/draft_pad.dart';
import '../../../services/usage_service.dart';
import 'assistant_state.dart';
// 2026-09-30: the spoken morning and Meeting Prep (features/briefing).
import '../../briefing/briefing_directives.dart';
import '../../people/address_sheet.dart';
import '../../shopping/shop_handoff.dart';
import '../../shopping/shopping_list_screen.dart';
import '../../shopping/shopping_service.dart';

part 'assistant_engine_events.dart';
part 'assistant_engine_calls.dart';
part 'assistant_engine_device.dart';
part 'assistant_engine_listening.dart';

/// The assistant experience's single source of truth (ChangeNotifier — the
/// state-management style used across this codebase; the UI observes it
/// with AnimatedBuilder/ListenableBuilder).
///
/// Owns: the voice conversation (listen -> the brain's turn -> her voice
/// -> listen again), every typed and tapped request, the phase state
/// machine, transcript and captions, tool/search/contact/call cards,
/// confirmations, cancellation, and every device action the brain hands
/// the phone.
class AssistantEngine extends ChangeNotifier {
  /// For the parts of this class kept in their own files.
  void _changed() => notifyListeners();

  AssistantEngine._() {
    AuthService.instance.onSignOut(_onSignedOut);
    _player.playingListenable.addListener(_onPlayback);
  }
  static final AssistantEngine instance = AssistantEngine._();

  // ---------------- THE BRAIN ----------------
  // The brain runs in the app and asks our server's models for every turn
  // and for the voice; the server is also the tool server
  // (lib/ai/brain.dart). Every spoken, typed and tapped
  // request is ONE brain turn: its words become the captions, its device
  // actions run through [_onEvent] exactly as they always did (and are
  // always answered), and its reply is spoken sentence by sentence through
  // [_player]. There is no socket and no session to keep alive.

  AssistantBrain? _brainMade;

  /// The app's one brain (made on first use).
  AssistantBrain get brain => _brainMade ??= AssistantBrain.standard(
        sink: _player,
        deviceContext: _deviceContext,
      );

  /// The assistant's voice out, and the brain's AudioSink: one gapless
  /// 24 kHz PCM stream player, shared with the greeting.
  PcmPlayer _player = PcmPlayer.instance;

  VoiceListener? _listenerMade;
  VoiceListener get _listener =>
      _listenerMade ??= VoiceListener.standard(ModelPorts.cloud());

  /// Speech with no model behind it: a fixed line (someone's message read
  /// out, a greeting) in the assistant's own voice.
  SpeechEngine? _speechMade;
  SpeechEngine get _speech =>
      _speechMade ??= SpeechEngine(port: ModelPorts.cloud());

  /// Talking over her: the microphone listens while she speaks.
  BargeInWatch? _bargeMade;
  BargeInWatch get _barge => _bargeMade ??= BargeInWatch(player: _player);
  // On again since 2026-11-24 (the owner: "when we start speaking, it
  // should hold and listen"); off from 2026-10-02. The Interrupt button on
  // the voice screen still calls [bargeIn] too.
  bool _bargeWatchOn = true;

  // ---------------- THE FAST VOICE (Gemini Live) ----------------
  // 2026-09-30: a spoken conversation runs on ONE Gemini Live session
  // (lib/ai/live_voice.dart) — her first sound ~0.6 s after the owner stops
  // instead of 5-8 s. Its tools still go through the brain (the same
  // approvals and device actions); the cascade (recogniser -> brain ->
  // Fola) answers whatever Live cannot, and every typed message.

  LiveVoice? _liveMade;
  StreamSubscription<LiveEvent>? _liveSub;

  /// Tests that hand the engine no Live voice run the cascade only.
  bool _liveOff = false;

  /// This conversation is running on Live now.
  bool _liveMode = false;

  /// Live failed in this conversation: the cascade carries it to the end.
  bool _liveGaveUp = false;

  LiveVoice get _live {
    final made = _liveMade ??= LiveVoice.standard(
      brain: brain,
      player: _player,
      deviceContext: _deviceContext,
      // Testers who said yes to "help improve": the owner can hear the
      // turn in the admin panel (2026-10-01).
      onTurnAudio: (a) => unawaited(TurnAudioUploader.send(a)),
      // And the whole conversation on one timeline (2026-12-20).
      onTapePiece: TurnAudioUploader.sendPiece,
    );
    _liveSub ??= made.events.listen(_onLive);
    made.onLevel ??= (l) => micLevel = l;
    return made;
  }

  /// Live is wanted for the next listen: the owner's switch, the server's,
  /// and no failure in this conversation.
  bool get _liveWanted =>
      !_liveOff &&
      !_liveGaveUp &&
      LiveVoicePrefs.enabled &&
      AiConfigStore.instance.current.live.on;

  /// Test seam: a scripted brain, listener, player and voice. The barge-in
  /// microphone stays off unless [bargeWatch]; the fast voice is off unless
  /// a [live] one is given.
  @visibleForTesting
  void debugUse({
    AssistantBrain? brain,
    VoiceListener? listener,
    PcmPlayer? player,
    SpeechEngine? speech,
    LiveVoice? live,
    bool bargeWatch = false,
  }) {
    if (brain != null) _brainMade = brain;
    if (listener != null) _listenerMade = listener;
    if (speech != null) _speechMade = speech;
    if (player != null && !identical(player, _player)) {
      _player.playingListenable.removeListener(_onPlayback);
      _player = player;
      _player.playingListenable.addListener(_onPlayback);
      _bargeMade = null;
    }
    _bargeWatchOn = bargeWatch;
    if (!identical(live, _liveMade)) {
      unawaited(_liveSub?.cancel());
      _liveSub = null;
      _liveMade = live;
    }
    _liveOff = live == null;
  }

  /// What every turn tells the server about this phone: what it may do
  /// (the permissions, so only tools that can work are offered) and where
  /// the owner is — the position that used to ride the live socket.
  static Future<Map<String, Object?>> _deviceContext() async {
    // The permissions take a dozen platform calls: read at most once a
    // minute (a revoked one still counts within a minute).
    final now = DateTime.now();
    final cached = _caps;
    if (cached == null ||
        now.difference(_capsAt) > const Duration(minutes: 1)) {
      _caps = await AssistantBrain.phoneContext();
      _capsAt = now;
    }
    final out = <String, Object?>{...?_caps};
    final lat = ApiService.geoLat;
    final lng = ApiService.geoLng;
    if (lat != null && lng != null) {
      // Four decimals (~11 m): plenty for "near me".
      double r4(double v) => (v * 10000).roundToDouble() / 10000;
      out['lat'] = r4(lat);
      out['lng'] = r4(lng);
      final acc = LocationService.instance.accuracy;
      if (acc != null && acc.isFinite) out['acc'] = acc.round();
    }
    return out;
  }

  /// What the next turn will tell the server about this phone (tests).
  @visibleForTesting
  static Future<Map<String, Object?>> debugDeviceContext() => _deviceContext();

  static Map<String, Object?>? _caps;
  static DateTime _capsAt = DateTime.fromMillisecondsSinceEpoch(0);

  // ---------------- observable state ----------------

  AssistantPhase phase = AssistantPhase.idle;

  /// The assistant's services answered the last turn (false after one that
  /// could not reach them).
  bool connected = true;
  String? errorMessage;

  /// Live mic loudness 0..1 while listening — drives the hero animation.
  ///
  /// A ValueNotifier of its own, NOT part of notifyListeners: level updates
  /// arrive several times a second for the whole conversation, and pushing
  /// each one through the engine's main listener rebuilt the entire
  /// conversation screen on every mic frame. Only the orb cares about this
  /// number, so only the orb listens to it.
  final ValueNotifier<double> micLevelListenable = ValueNotifier<double>(0);
  double get micLevel => micLevelListenable.value;
  set micLevel(double v) => micLevelListenable.value = v;

  /// HER VOICE'S LOUDNESS, 0..1, asked by the orb's rings on each frame
  /// while she speaks (2026-09-25: "only the speaker should move forward
  /// and backwards"): the reply audio's own level at the moment it is
  /// heard; with none of hers playing here, the level the engine holds.
  double speakerLevelNow() {
    if (_player.playing) return _player.levelNow();
    return phase == AssistantPhase.speaking ? micLevel : 0;
  }

  /// True once the reply being spoken has all been generated: its words
  /// are all here, though the speaker may still be playing them. The
  /// captions use it to land the last word with the last of the voice.
  bool replyComplete = false;

  /// How much of her reply, as received so far, is still to be heard.
  Duration get speakingRemaining =>
      _player.playing ? _player.remaining : Duration.zero;

  /// Interim transcript while the user is still speaking (device-side).
  String partial = '';

  /// True while the HOME orb is running the conversation inline (no
  /// conversation screen). Captions are always produced in this mode —
  /// they are the only visual feedback the user gets.
  bool inlineVoice = false;

  /// Starts the inline conversation from the Home orb.
  /// Bumped on every tap that starts a conversation: the voice screen
  /// plays its wake-up animation (2026-10-04).
  final ValueNotifier<int> wake = ValueNotifier<int>(0);
  DateTime wokeAt = DateTime(2000);

  /// [openingNote]: the page speaks first, in its own words (the Jyotish
  /// guru greets and gives today's reading, or asks for birth details).
  /// No generic hello is played; the note is the conversation's first turn.
  Future<void> beginInlineConversation({String? name, String? openingNote}) async {
    // A second tap while a start is still running must not stack another
    // one on top of it.
    if (_starting) {
      AppLog.add('orb', 'start already in progress — ignoring tap');
      return;
    }
    wokeAt = DateTime.now();
    wake.value++;
    _starting = true;
    // Every new conversation tries the fast voice again, whatever an
    // earlier one gave up on.
    _liveGaveUp = false;
    // THE FAST VOICE CONNECTS AS THE ORB OPENS: the instruction, tools and
    // session are warmed in parallel so the microphone can open promptly.
    if (_liveWanted) unawaited(_live.warm().catchError((Object _) => false));
    inlineVoice = true;
    notifyListeners();
    // Play the shared, server-cached greeting in the same fixed female
    // voice used by every OpenAI live conversation.
    final now = DateTime.now();
    if (openingNote != null) {
      // The page's own first words replace the hello (see [openingNote]).
      _lastGreetedAt = now;
    } else if (_liveWanted && now.difference(_lastGreetedAt) >= _greetCooldown) {
      // A cache miss falls back to a fixed-line response from the Live voice.
      _lastGreetedAt = now;
      _openingDue = true;
      _openingClip = _playOpeningGreeting();
    } else if (now.difference(_lastGreetedAt) >= _greetCooldown &&
        MissedCallsService.instance.hasUnmentioned) {
      // CALLS WERE MISSED: the greeting is the one that mentions them,
      // said once the conversation is up. A separate hello would repeat it.
      _lastGreetedAt = now;
      _helloInMention = true;
    } else if (now.difference(_lastGreetedAt) >= _greetCooldown) {
      _lastGreetedAt = now;
      final hello = _openingLine;
      // The microphone opens only once this has played: it comes out of
      // the same loudspeaker, and heard, it would be the owner's first
      // words. The pre-recorded hello in the OpenAI voice plays first
      // (owner, 2026-12-18: "Hello Sir" showed but was silent here).
      _greeting = _playRecordedGreeting(hello);
    }
    _startCancelled = false;
    try {
      // HARD CEILING: a wedged plugin must never hang the tap.
      await beginConversation(name: name).timeout(
        const Duration(seconds: 20),
        onTimeout: () => AppLog.add('orb', 'start timed out after 20s'),
      );
    } catch (e) {
      AppLog.add('orb', 'start failed: $e');
    } finally {
      _starting = false;
      _greeting = null;
    }
    // STOPPED WHILE CONNECTING (client, 1 Oct: "I have to tap twice, it
    // looks stuck"). The tap that stopped it landed mid-connect; the
    // session that finished connecting afterwards must not come back up.
    if (_startCancelled) {
      _startCancelled = false;
      AppLog.add('orb', 'start cancelled by a tap');
      await leaveConversation();
      return;
    }
    // Nothing came up: the tap achieved nothing. Reset so the orb is
    // honestly idle and the next tap is a clean attempt, and say so.
    if (!_voiceOn) {
      inlineVoice = false;
      await _stopVoice();
      _setPhase(AssistantPhase.idle, silent: true);
      notifyListeners();
      // A phone call is why, not the network: retrying would fail again.
      if (PhoneStateGuard.instance.inCall) {
        AppLog.add('orb', 'start refused: a phone call is on');
        AppFeedback.toast("I can't listen during a phone call.");
        return;
      }
      AppLog.add('orb', 'start produced no session');
      AppFeedback.toast("I was unable to connect. Tap the orb to try again.");
      return;
    }
    if (openingNote != null) unawaited(_tellModel(openingNote));
  }

  /// True while the greeting is being synthesised through the same speech
  /// engine used for cascade replies.
  bool greetingPlaying = false;

  Future<bool>? _openingClip;

  Future<bool> _playOpeningGreeting() async {
    final line = _openingLine;
    greetingPlaying = true;
    _captionLine('hari', line);
    notifyListeners();
    final played = await GreetingVoice.instance.play(line);
    if (!played) {
      greetingPlaying = false;
      notifyListeners();
      unawaited(GreetingVoice.instance.prewarm(line));
      return false;
    }
    await _player.drained();
    greetingPlaying = false;
    notifyListeners();
    return true;
  }

  /// The classic-voice tap: the pre-recorded hello in the OpenAI voice,
  /// fetched now if it is not cached yet; the speech engine only if the
  /// recording cannot be had.
  Future<void> _playRecordedGreeting(String line) async {
    final epoch = _sayEpoch;
    greetingPlaying = true;
    _captionLine('hari', line);
    notifyListeners();
    var played = false;
    try {
      played = await GreetingVoice.instance.play(line);
      if (!played && epoch == _sayEpoch) {
        await GreetingVoice.instance
            .prewarm(line)
            .timeout(const Duration(milliseconds: 2500));
        if (epoch == _sayEpoch) played = await GreetingVoice.instance.play(line);
      }
      if (played) await _player.drained();
    } catch (e) {
      AppLog.add('greeting', 'recorded hello failed: $e');
    }
    if (epoch != _sayEpoch) return;
    if (played) {
      greetingPlaying = false;
      notifyListeners();
      return;
    }
    AppLog.add('greeting', 'no recorded hello — speaking it instead');
    await _sayGreeting(line);
  }

  Future<bool> _sayGreeting(String hello) async {
    final line = hello.trim();
    if (line.isEmpty) return false;
    final epoch = ++_sayEpoch;
    greetingPlaying = true;
    _captionLine('hari', line);
    notifyListeners();
    try {
      // Use the exact speech pipeline that speaks cascade replies.
      await for (final chunk in _speech.synthesizeChunks(line)) {
        if (epoch != _sayEpoch) return false;
        await _player.play(chunk.pcm, sampleRate: chunk.sampleRate);
      }
      if (epoch != _sayEpoch) return false;
      await _player.drained();
      replyComplete = true;
      return true;
    } catch (e) {
      AppLog.add('voice', 'could not speak the greeting: $e');
    } finally {
      if (epoch == _sayEpoch) {
        greetingPlaying = false;
        notifyListeners();
      }
    }
    return false;
  }

  /// The orb's hello while it is being started (the mic waits for it).
  Future<void>? _greeting;

  /// True while a start is running, so taps cannot pile up.
  bool _starting = false;

  /// The caption overlay reads this to appear the INSTANT the orb is
  /// tapped — a connecting orb on a dimmed page beats a frozen screen.
  bool get starting => _starting;

  /// Holds the session on "Connecting…" for a test (the voice screen's
  /// still, idle orb).
  @visibleForTesting
  set debugStarting(bool v) => _starting = v;

  /// A stop that arrived while [beginInlineConversation] was connecting.
  bool _startCancelled = false;

  /// Tap-again on the orb: full clean shutdown — at ANY point, including
  /// mid-connect (the start sees [_startCancelled] and stands down).
  Future<void> endInlineConversation() async {
    if (_starting) _startCancelled = true;
    inlineVoice = false;
    await leaveConversation();
    if (_nameStale) await nameChanged();
  }

  /// RENAMED (owner, 2026-11-22: renamed to Saanvi, the voice still said
  /// "My name is Aira"). A voice session warmed before the rename carries
  /// the old name in its instruction, and the cached greeting may say it:
  /// both are let go so the next tap connects with the new name. In the
  /// middle of a conversation (renamed by voice) it waits for the end.
  bool _nameStale = false;
  Future<void> nameChanged() async {
    unawaited(GreetingVoice.instance.clear());
    if (_starting || inlineVoice || _voiceOn) {
      _nameStale = true;
      return;
    }
    _nameStale = false;
    await _live.discard();
  }

  /// Which professional assistant answers (Doctor's, Advocate's, …); null
  /// is the everyday one. A voice session warmed as the other assistant
  /// carries the old instruction, so it is let go and the next tap
  /// connects as this one.
  Future<void> useRole(AssistantRole? role) async {
    if (AssistantRole.current.value == role) return;
    AssistantRole.current.value = role;
    AppLog.add('role', role?.name ?? 'everyday assistant');
    if (!_starting && !inlineVoice && !_voiceOn) await _live.discard();
  }

  final List<TranscriptEntry> transcript = [];
  final List<ToolActivity> activities = [];

  String? searchQuery;
  List<SearchResult> searchResults = const [];

  /// Saved documents recalled by this turn ("pull up patient Ramesh's
  /// file") — shown as cards while the reply is spoken.
  List<UserDocument> documentCards = const [];

  /// Shows the duplicate-name contact picker. Set by the app shell; the
  /// callback receives the spoken name, the candidates, and a sink for the
  /// user's tap (null = dismissed).
  void Function(String spokenName, List<ContactMatch> matches,
      void Function(ContactMatch?) onChosen)? onPickContact;

  /// The name the current call lookup is resolving ("Manish").
  String _pendingLookupName = '';

  /// UI hook (registered by HomeShell): present recalled documents as the
  /// full-screen swipe gallery, over whatever screen the user is on.
  bool Function(List<UserDocument> documents)? onShowDocuments;

  /// Interpreter mode ("be my translator") — while true the model
  /// translates what it hears instead of assisting. Never survives the
  /// conversation it was asked in.
  bool translatorActive = false;

  /// Live captions (Settings toggle): the line currently being spoken by
  /// either side, shown at the bottom of the conversation screen. Only
  /// this notifier rebuilds — never the whole screen per fragment.
  final ValueNotifier<CaptionLine?> caption = ValueNotifier(null);

  /// Mirrored from SharedPreferences; when off, nothing is published.
  static bool captionsEnabled = false;
  static const _captionsPrefKey = 'captions_enabled';

  static Future<void> loadCaptionPref() async {
    try {
      final p = await SharedPreferences.getInstance();
      captionsEnabled = p.getBool(_captionsPrefKey) ?? false;
    } catch (_) {}
  }

  /// The whole line [speaker] has said so far this turn (the recogniser and
  /// the brain both hand over everything so far, not just what is new).
  void _captionLine(String speaker, String text) {
    if (!captionsEnabled && !inlineVoice) return;
    // Anything being said, by either side, is activity — the idle-stop
    // clock starts over (a long monologue must never be cut short).
    _armIdleStop(phase);
    var t = text.trim();
    if (t.isEmpty) return;
    // The whole turn, lyrics-style — the bar scrolls, it never elides.
    // A hard cap only guards against a runaway reply.
    if (t.length > 6000) t = t.substring(t.length - 6000);
    caption.value = CaptionLine(speaker, t);
  }

  /// SPEAKER MUTED — the assistant keeps working, it just stops talking.
  ///
  /// His ask, 2026-09-21: "in the top add a btn to mute and unmute when
  /// agent speaks, bcs some will just read the caption". NOT ending the
  /// session and NOT muting the microphone: the conversation continues,
  /// the captions keep arriving, the answer is read rather than heard.
  bool speakerMuted = false;

  void setSpeakerMuted(bool v) {
    if (speakerMuted == v) return;
    speakerMuted = v;
    // Dropped at the player: the clock runs as if she spoke, so the turn
    // opens and closes exactly as it does out loud.
    _player.muted = v || !_foreground;
    if (v) {
      // Whatever is mid-sentence right now stops mid-sentence.
      unawaited(_player.stop());
      unawaited(_bargeMade?.stop());
    }
    AppLog.add('voice', v ? 'speaker muted' : 'speaker unmuted');
    notifyListeners();
  }

  /// SOMETHING TYPED INSTEAD OF SPOKEN, mid-session ("add a beautiful text
  /// bar where user can type and send instead of speaking"): the text box
  /// has focus, so typed means typed — the microphone stops listening
  /// until the keyboard closes.
  bool _typing = false;

  void setTyping(bool on) {
    if (_typing == on) return;
    _typing = on;
    AppLog.add('voice', on ? 'typing: mic paused' : 'typing done: mic back');
    if (on) {
      if (_listening) unawaited(_stopListening());
      _idleStop?.cancel();
      _idleStop = null;
    } else {
      _maybeListen();
      _armIdleStop(phase); // the quiet clock starts only once they stop typing
    }
    // The voice screen says so: "Listening…" while the mic is paused was
    // the screen contradicting what was happening (2026-09-24, s5.png).
    notifyListeners();
  }

  /// The microphone is paused because the user is typing.
  bool get micPausedForTyping => _typing;

  /// A message typed in the conversation: its own turn (a chat turn — the
  /// server never lets the model stay silent on typed words), answered out
  /// loud while the conversation is running.
  Future<void> sendTypedMessage(String text) async {
    final t = text.trim();
    if (t.isEmpty) return;
    await _runTurn(t, mode: BrainMode.chat, speak: _voiceOn || inlineVoice);
  }

  void _clearCaption() => caption.value = null;

  /// What the assistant is doing RIGHT NOW ("Searching the web…") — a
  /// small chip on the conversation screen, so background work never
  /// reads as the app hanging. Null = nothing running.
  /// THE DAY'S COMMITMENTS, held for the panel. Same reasoning as the
  /// headlines: a list read aloud tells the user nothing they can act on,
  /// so the voice gives the count and the next one or two while the whole
  /// day sits on screen.
  List<ScheduleItem> scheduleItems = const [];
  String scheduleDay = '';

  /// Sources that could not be read. A failed calendar is NOT an empty
  /// calendar, and the panel says so rather than looking complete.
  List<String> scheduleFailed = const [];

  /// True when the panel holds the AI DAY PLAN (plan_day, 2026-12-21)
  /// rather than the day's commitments: same sheet, time blocks instead of
  /// appointments, and a one-line note of advice for the day.
  bool schedulePlan = false;
  String schedulePlanNote = '';

  /// "14:30" → "2:30 pm", the way the schedule panel shows times.
  static String _clock12(String hhmm) {
    final m = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(hhmm.trim());
    if (m == null) return hhmm;
    final h = int.parse(m.group(1)!);
    final min = m.group(2)!;
    final h12 = h % 12 == 0 ? 12 : h % 12;
    return '$h12:$min ${h < 12 ? 'am' : 'pm'}';
  }

  void clearSchedule() {
    if (scheduleItems.isEmpty) return;
    scheduleItems = const [];
    scheduleDay = '';
    scheduleFailed = const [];
    schedulePlan = false;
    schedulePlanNote = '';
    notifyListeners();
  }

  /// TODAY'S HEADLINES, held for the panel. Ten of them read aloud takes
  /// over a minute and nobody remembers the fourth, so the list lives on
  /// screen and the voice covers only the top few.
  List<NewsItem> newsItems = const [];
  String newsTopic = '';

  /// read_news_story's news_focus (build 111): the story being read comes
  /// to the front of the deck. A new request object every time, so asking
  /// for the same story twice still moves the deck.
  final ValueNotifier<NewsFocusRequest?> newsFocus = ValueNotifier(null);

  // The deck closed last, so "read me the second one" can bring it back.
  List<NewsItem> _closedNews = const [];
  String _closedNewsTopic = '';

  void clearNews() {
    if (newsItems.isEmpty) return;
    _closedNews = newsItems;
    _closedNewsTopic = newsTopic;
    newsItems = const [];
    newsTopic = '';
    notifyListeners();
  }

  /// Fresh stories for the deck from its own Refresh — no turn, no voice.
  void showNews(List<NewsItem> items, {String topic = ''}) {
    newsItems = items;
    newsTopic = topic;
    notifyListeners();
  }

  /// One device action through the dispatcher, as the brain hands it over.
  @visibleForTesting
  void debugEvent(Map<String, dynamic> e) => unawaited(_onEvent(e));

  final ValueNotifier<String?> activityLabel = ValueNotifier(null);

  /// Who has control of the running turn — the manager agent and the
  /// specialists it chose — and which of them runs the current tool.
  /// Null between turns and when the manager stayed out of it.
  /// [done]: the specialist ids that have finished their part; [over]:
  /// the reply is out — the turn stays on screen a moment, all done.
  final ValueNotifier<AgentTurn?> agentControl = ValueNotifier(null);

  /// Clears [agentControl] shortly after the turn ends.
  Timer? _agentClear;

  /// The status line's words for the phase: while a tool runs
  /// (RESPONDING) the tool's own ("Checking your calendar…").
  String get phaseLabel => phase == AssistantPhase.responding
      ? (activityLabel.value ?? phase.label)
      : phase.label;

  /// Friendly present-tense labels per tool; anything unknown says
  /// "Working on it…" rather than leaking an internal tool name.
  static String _labelForTool(String tool) {
    if (tool.startsWith('web_search') || tool.startsWith('search_')) {
      return 'Searching…';
    }
    if (tool.contains('calendar') || tool.contains('event')) {
      return 'Checking your calendar…';
    }
    if (tool.startsWith('find_') || tool.startsWith('list_')) {
      return 'Retrieving details…';
    }
    if (tool.startsWith('remember_') || tool.startsWith('update_')) {
      return 'Saving…';
    }
    return switch (tool) {
      'create_reminder' => 'Saving the reminder…',
      'schedule_task' => 'Scheduling…',
      'cancel_scheduled_task' => 'Cancelling…',
      'send_agent_message' => 'Sending the message…',
      'lookup_person' || 'recall_memory' => 'Checking saved details…',
      'get_last_document' || 'associate_document' => 'Retrieving the document…',
      'daily_brief' => 'Preparing your brief…',
      'get_weather' => 'Checking the weather…',
      'place_phone_call' => 'Preparing the call…',
      'capture_document' => 'Opening the camera…',
      'generate_image' || 'generate_video' => 'Generating…',
      // A multi-step plan runs several tools behind this one label, so it
      // says so — 'Working on it…' for twenty seconds reads as a hang.
      'start_task' => 'Completing the steps…',
      'translator_mode' => 'Switching modes…',
      'set_morning_brief' => 'Updating your brief…',
      'read_news_story' => 'Reading the story…',
      'plan_my_day' => 'Planning your day…',
      'complete_priority' || 'check_habit' => 'Marking as completed…',
      'add_habit' => 'Adding the habit…',
      'start_focus' => 'Starting focus session…',
      'momentum_status' => 'Checking your progress…',
      _ => 'Processing…',
    };
  }

  /// AI creation just generated for the user ("draw me a poster") — the
  /// backend saved it as a document and sent its JSON along; shown as a
  /// large card until the next turn starts.
  UserDocument? generatedImage;
  String generatedImagePrompt = '';

  /// A written piece Hari just composed (present_text) — a speech, email
  /// draft, decision breakdown — shown in a reader card until next turn.
  String? presentedTitle;
  String? presentedText;

  ContactMatch? foundContact;
  List<ContactMatch> ambiguousContacts = const [];
  PendingConfirmation? pendingConfirmation;

  /// An event read off a picture the user picked (look_at_screenshot):
  /// offered as one tap — a reminder, or the phone's calendar. The server
  /// always resolved it ("this Sunday" → a date); nothing here read it
  /// (2026-09-27). Like a confirmation it waits for the user, so a new
  /// answer does not retire it — a tap, the ✕ or a new turn does.
  VisionAction? seenEvent;

  /// The call card. Stamped on every change, so a call the server stopped
  /// reporting on cannot hold a session open forever ([callStillRunning]).
  CallStatusInfo? get callStatus => _callStatus;
  set callStatus(CallStatusInfo? v) {
    _callStatus = v;
    _callStatusAt = DateTime.now();
  }

  CallStatusInfo? _callStatus;
  DateTime _callStatusAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// The server gives a call to a business or a meeting contact 180 s to
  /// finish, and reports only CHANGES of state — a long "Speaking with
  /// them" sends nothing for minutes. Past this with no word, it is over.
  static const _callStatusCap = Duration(minutes: 4);

  /// Is a call the assistant placed still under way? Ringing, speaking
  /// with them, getting the answer — anything short of an end state, and
  /// heard of within [_callStatusCap].
  static bool callStillRunning(
          CallStatusInfo? s, DateTime changedAt, DateTime now) =>
      s != null && !s.done && now.difference(changedAt) < _callStatusCap;

  /// Set by HomeShell: opens the conversation screen (same navigation as
  /// tapping the mic) and returns true, or returns false when it is
  /// already on screen. A tapped message notification uses this so the
  /// assistant POPS UP, delivers the message through the live session,
  /// and is already listening for the reply — instead of narrating over
  /// whatever screen happened to be open.
  bool Function()? onOpenConversation;
  bool requestConversationOpen() {
    try {
      return onOpenConversation?.call() ?? false;
    } catch (_) {
      return false;
    }
  }

  /// True while a DEVICE FLOW owns the screen (camera capture, gallery
  /// pick, a signature). The microphone must NOT listen then — it recorded
  /// shutter clicks and camera-app silence, and every empty transcript was
  /// answered with "I couldn't hear that clearly".
  bool _deviceFlowActive = false;

  Timer? _stuckWatchdog;

  // ---------------- HER VOICE ----------------

  /// Bumped to silence a fixed line mid-way (barge-in, leaving, pausing).
  int _sayEpoch = 0;

  /// THE MANAGER HAS THE FLOOR (owner, 2026-12-02): true while his answer
  /// is being said in his own voice. The voice screen shows his panel.
  final ValueNotifier<bool> managerOn = ValueNotifier(false);

  /// Says the Manager's answer in his voice and tells Live whether it was
  /// heard ([LiveManager.done]): the assistant carries on only after it.
  Future<void> _managerSpeaks(LiveManager m) async {
    var said = false;
    try {
      transcript.add(TranscriptEntry(
          TranscriptRole.assistant, '${m.label}: ${m.line}'));
      _captionLine('hari', m.line);
      managerOn.value = true;
      notifyListeners();
      if (speakerMuted) {
        // Muted: his words are on screen, which counts as said.
        said = true;
        return;
      }
      if (!_foreground || PhoneStateGuard.instance.inCall) return;
      // Her "let me get my manager" is heard out first.
      if (_player.playing) {
        await _player
            .drained()
            .timeout(const Duration(seconds: 8), onTimeout: () {});
      }
      final epoch = _sayEpoch;
      await for (final c
          in _speech.synthesizeChunks(m.line, voice: m.voice)) {
        if (epoch != _sayEpoch) break;
        await _player.play(c.pcm, sampleRate: c.sampleRate);
        said = true;
      }
      if (epoch == _sayEpoch) await _player.drained();
    } catch (e) {
      AppLog.add('voice', 'the Manager could not speak: $e');
    } finally {
      managerOn.value = false;
      if (!m.done.isCompleted) m.done.complete(said);
      notifyListeners();
    }
  }

  /// Says [text] in the assistant's own voice with NO model behind it:
  /// Gemini TTS through the speech engine, into the player. For words that
  /// are fixed — someone's message read out when no conversation is
  /// running.
  Future<void> _speakDirect(String text) async {
    final line = text.trim();
    if (line.isEmpty || speakerMuted || !_foreground) {
      // Nothing is said (muted: the caption says it), and the conversation
      // listens on — or a hand-over left it on "Thinking" for good.
      _maybeListen();
      return;
    }
    if (PhoneStateGuard.instance.inCall) return; // never over a phone call
    // Never into an open microphone: it would hear her as the owner.
    if (_listening) await _stopListening();
    final epoch = _sayEpoch;
    final phone = PhoneVoice.say;
    if (AiConfigStore.instance.current.phoneSpeaks && phone != null) {
      await phone(SpeechEngine.forSpeech(line));
      _maybeListen();
      return;
    }
    try {
      await for (final c in _speech.synthesizeChunks(line)) {
        if (epoch != _sayEpoch) break;
        await _player.play(c.pcm, sampleRate: c.sampleRate);
      }
      if (epoch == _sayEpoch) await _player.drained();
    } catch (e) {
      AppLog.add('voice', 'could not speak a line: $e');
    }
    _maybeListen();
  }

  /// The player started or stopped sounding: the orb follows her voice,
  /// the barge-in microphone listens only while she is audible, and the
  /// conversation listens again once she has finished.
  void _onPlayback() {
    if (_player.playing) {
      if (phase != AssistantPhase.speaking) {
        _setPhase(AssistantPhase.speaking, silent: true);
      }
      // The fast voice watches for barge-in on its own microphone.
      if (_voiceOn &&
          _bargeWatchOn &&
          !speakerMuted &&
          _foreground &&
          !_liveMode) {
        unawaited(_barge.start(_onBargeIn));
      }
    } else {
      micLevel = 0;
      _lastLifeAt = DateTime.now(); // her answer was the last sign of life
      if (_bargeWatchOn) unawaited(_bargeMade?.stop());
      if (phase == AssistantPhase.speaking && !_turnRunning) {
        _setPhase(
            _voiceOn ? AssistantPhase.listening : AssistantPhase.completed,
            silent: true);
      }
      _maybeListen();
    }
    notifyListeners();
  }

  /// Tools that change what should be ringing on this phone. Anything
  /// here re-arms the local alarms as soon as the tool reports back,
  /// rather than waiting for a throttled brief refresh.
  static bool _remindersTouchedBy(String? tool) => const {
        'create_reminder',
        'update_reminder',
        'set_alarm',
        'schedule_task',
        'cancel_scheduled_task',
        'schedule_patient_recall',
      }.contains(tool ?? '');

  /// A finished turn may have created a reminder or commitment — reflect it
  /// on the Home brief now instead of whenever the 5-minute timer next
  /// fires (users read "restart the app to see it" otherwise). Throttled so
  /// rapid back-and-forth turns don't hammer /brief.
  DateTime _briefRefreshedAt = DateTime.fromMillisecondsSinceEpoch(0);
  void _refreshBriefSoon() {
    final now = DateTime.now();
    // 5s: just enough to collapse a rapid burst of turns into one fetch.
    // The old 20s window meant a freshly created reminder could sit
    // invisible on Home/calendar — "I added it but nothing changed".
    if (now.difference(_briefRefreshedAt) < const Duration(seconds: 5)) {
      return;
    }
    _briefRefreshedAt = now;
    // Small delay so the backend has committed the turn's side effects.
    Future.delayed(const Duration(seconds: 2), () {
      BriefService.instance.refresh(force: true);
    });
  }

  /// A busy phase that lasts 35 s without a new event surfaces a retryable
  /// error instead of a spinner forever. Listening and speaking are not
  /// "stuck": the listener and the player end those themselves.
  void _armWatchdog() {
    _stuckWatchdog?.cancel();
    _stuckWatchdog = null;
    // A Live turn has its own watch (LiveVoice hands a stalled turn to the
    // cascade), and must not be cancelled from here.
    if (_liveTurnRunning) return;
    if (!phase.busy ||
        phase == AssistantPhase.listening ||
        phase == AssistantPhase.speaking) {
      return;
    }
    _stuckWatchdog = Timer(const Duration(seconds: 35), () {
      _stuckWatchdog = null;
      if (phase.busy &&
          phase != AssistantPhase.listening &&
          phase != AssistantPhase.speaking) {
        unawaited(_brainMade?.cancel());
        _setLocalError('The request timed out. Please try again.');
      }
    });
  }

  // ---------------- lifecycle ----------------

  bool _started = false;

  /// Stops the engine's standing timer (tests tear the engine down with
  /// this).
  @visibleForTesting
  void cancelReconnect() {
    _locationTicker?.cancel();
    _locationTicker = null;
  }

  /// Skips [start]'s phone-wide side effects (tests).
  @visibleForTesting
  void debugMarkStarted() => _started = true;

  Future<void> start() async {
    if (_started) return;
    _started = true;
    unawaited(loadCaptionPref());
    unawaited(LiveVoicePrefs.load());
    // The saved server override must win the race against the first turn.
    await ApiService.loadServerOverride();
    // Begin the realtime handshake as soon as the app is ready, so the
    // user's mic tap can start listening without waiting for the socket.
    if (_foreground) prewarmVoice();
    // INCOMING-CALL GUARD: the instant the phone rings or a call connects,
    // the assistant goes silent and lets go of the microphone.
    PhoneStateGuard.instance.start(
      onCallActive: _onPhoneCallActive,
      onCallEnded: _onPhoneCallEnded,
    );
    // Mirror the address book so "tell mom I'll be late" can be resolved
    // by the server's tools. Never delays the assistant coming up.
    ContactsSyncService.instance.maybeSync();
    // Where the owner is, kept current while the app is on screen, and
    // calls missed while it was closed (the Home card; never a dialog).
    _startLocationTicker();
    unawaited(MissedCallsService.instance.check());
    // The brain's config (models, voice, routing words), ready before the
    // first turn. Deliberately NO listening and NO greeting:
    // the microphone opens only when the owner taps the orb.
    unawaited(brain.prepare().catchError((_) {}));
  }

  /// The owner opened the conversation — THIS is the moment the assistant
  /// may speak and the microphone may open.
  Future<void> beginConversation({String? name}) async {
    if (name != null && name.isNotEmpty) greetingName = name;
    _conversationOpen = true;
    // Any way into the conversation warms the fast voice (the orb's tap
    // already has: one connection either way).
    if (_liveWanted) unawaited(_live.warm().catchError((Object _) => false));
    // Calls missed since the last look, read while the conversation opens
    // so the greeting can mention them.
    final missedCheck = MissedCallsService.instance.check(force: true);
    _missedCheck = missedCheck;
    await start();
    if (!await _startVoice()) return;
    // On the fast voice they follow its greeting (_listenLive); whichever
    // side gets here first takes the check, so they are said once.
    if (!_openingDue && identical(_missedCheck, missedCheck)) {
      _missedCheck = null;
      unawaited(_mentionMissedCalls(missedCheck));
    }
  }

  /// Set when the orb tap left its hello to the missed-calls mention.
  bool _helloInMention = false;

  /// The tap's greeting is still to be said by the fast voice, once its
  /// session is up (_greetOnLive), or by the classic one if it is not.
  bool _openingDue = false;
  Future<void>? _missedCheck;

  /// Connects the fast voice before the orb is tapped (the app coming to
  /// the front), so the tap listens at once instead of ~4 s later
  /// (measured on the owner's phone, 2026-09-30). A session nobody uses
  /// closes itself ([AiLive.idleCloseSec]).
  void prewarmVoice() {
    if (_voiceOn) return;
    // The recorded hello is needed whichever voice answers.
    if (!_liveWanted) {
      unawaited(_prewarmOpeningGreeting());
      return;
    }
    unawaited(_prewarmVoice());
  }

  Future<void> _prewarmVoice() async {
    // Which voice this is comes from the server's config; at app start it
    // may still be loading.
    await AiConfigStore.instance.get();
    if (_voiceOn || !_liveWanted) return;
    // No cooldown (2026-10-06): one used to block the warm-up when the
    // previous one had just closed, so that tap connected from nothing.
    // warm() does nothing while a session is open or connecting.
    // Have the speaker stream ready before the user taps. Live can answer
    // the opening greeting while Android is bringing up the microphone.
    unawaited(_player.warm());
    unawaited(_prewarmOpeningGreeting());
    unawaited(_live.warm().catchError((Object _) => false));
  }

  Future<void> _prewarmOpeningGreeting() async {
    await Future.wait([AiConfigStore.instance.get(), LiveVoicePrefs.load()]);
    await GreetingVoice.instance.prewarm(_openingLine);
  }

  /// HER HELLO ON THE FAST VOICE: said by Live itself, in the voice she
  /// answers in, as soon as the prewarmed session is ready and before the
  /// microphone opens.
  Future<bool> _greetOnLive(int epoch) async {
    if (epoch != _voiceEpoch || !_foreground || PhoneStateGuard.instance.inCall) {
      return false;
    }
    // Keep the realtime opener short and deterministic. The realtime voice
    // says this itself after the mic is live; no separately recorded clip.
    final line = _openingLine;
    // The realtime model speaks first only when told plainly to begin now (OpenAI's
    // guide: say what to say, that it starts immediately, then listen).
    final said = await _live.greet(
        '[SYSTEM] Speak first, right now, in English: say exactly '
        '"$line" and nothing before or after it. Then stop and listen. BUT if I '
        'have already said something, skip the greeting and answer what I said.',
        openingLine: line);
    if (!said) AppLog.add('voice', 'hello skipped: he was already talking');
    return said;
  }

  /// The classic voice's greeting, when the fast voice could not start.
  Future<void> _greetOnCascade() async {
    await _sayGreeting(_openingLine);
  }

  /// THE GREETING MENTIONS MISSED CALLS, ONCE.
  ///
  /// Owner, 2026-09-24: "it should report when we have any missed calls".
  /// Said by the assistant itself, so the calls are in the conversation —
  /// "call him back" then just works — and never repeated for calls
  /// already mentioned (MissedCallsService.takeMention).
  Future<void> _mentionMissedCalls(Future<void> check) async {
    try {
      await check.timeout(const Duration(seconds: 3));
    } catch (_) {}
    final hello = _helloInMention;
    _helloInMention = false;
    if (!_conversationOpen || PhoneStateGuard.instance.inCall) return;
    final svc = MissedCallsService.instance;
    final calls = svc.unmentioned;
    final line = svc.takeMention(
      honorific: honorific(gender: AuthService.instance.user?.gender),
      hello: hello,
    );
    // Nothing new after all (called back meanwhile): the conversation
    // simply opens listening, as it always does.
    if (line == null) return;
    AppLog.add('calls', 'greeting mentions ${calls.length} missed call(s)');
    final back = [
      for (final g in CallHistory.group(calls).take(CallHistory.maxEntries))
        if (g.latest.dialable.isNotEmpty)
          '${g.latest.label} (${g.latest.dialable})',
    ];
    await _tellModel('[SYSTEM] Say exactly this to me now, nothing before or '
        'after it: "$line" If I have already asked for something, answer '
        'that first and then say it. Then wait for me.'
        '${back.isEmpty ? '' : ' If I ask to call someone back, use '
            'place_phone_call with the name or number: ${back.join('; ')}.'}');
  }

  /// The Missed calls card's Call back: the owner's tap is the go-ahead,
  /// so it dials straight away and says what really happened.
  Future<void> callBackMissed(CallEntry c) async {
    final phone = c.dialable;
    if (phone.isEmpty) return;
    MissedCallsService.instance.remove(c);
    _localCallVia = 'phone';
    await _dialAndReport(ContactMatch(id: '', name: c.label, phone: phone));
  }

  /// When the greeting was last actually spoken. Opening the mic and
  /// SAYING HELLO are different things, and only one of them should happen
  /// every time the app comes forward.
  DateTime _lastGreetedAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Long enough that flicking to another app and back is silent, short
  /// enough that coming back to the app later is still greeted.
  // NONE (owner, 2026-10-04): "Hello Sir" on EVERY tap of the orb, in the
  // voice she answers in — every conversation, not only the first. Was 15 min.
  static const _greetCooldown = Duration.zero;

  /// A call started/rang — a real phone call always wins the audio: the
  /// conversation ends, nothing speaks and nothing listens.
  Future<void> _onPhoneCallActive() async {
    if (_voiceOn || inlineVoice) {
      await leaveConversation();
      return;
    }
    _sayEpoch++;
    await _brainMade?.cancel();
    await _player.stop();
    if (phase != AssistantPhase.idle) {
      _setPhase(AssistantPhase.idle, silent: true);
    }
    notifyListeners();
  }

  void _onPhoneCallEnded() {
    // Nothing to resume — the owner taps the orb when they want to talk.
    if (phase != AssistantPhase.idle && !phase.busy) {
      _setPhase(AssistantPhase.idle, silent: true);
    }
  }

  @override
  void dispose() {
    _stuckWatchdog?.cancel();
    super.dispose();
  }

  // ---------------- THE VOICE CONVERSATION ----------------
  // listen (the phone's own recogniser, on-device first, in the owner's
  // language) -> the brain's turn -> her reply, spoken sentence by
  // sentence -> listen again, until the owner ends it (the orb, "bye",
  // end_conversation) or a minute passes with nobody talking. Talking
  // over her, or tapping, stops her at once (barge-in).

  bool _voiceOn = false;

  /// The voice conversation is running — listening, thinking or speaking.
  /// (It used to mean the live socket was open; every screen asks it.)
  bool get liveActive => _voiceOn;

  /// The fast voice is still connecting: nothing said now is heard
  /// (2026-10-02, the owner: "the client is speaking while it is still
  /// connecting — show something until it is ready, then a ping").
  bool get connecting => _voiceOn && _liveStarting;

  /// Marks a conversation as running without its loop (widget tests that
  /// show the voice screen).
  @visibleForTesting
  set debugVoiceOn(bool on) {
    _voiceOn = on;
    if (on) {
      _listening = true; // the microphone a running conversation has open
      return;
    }
    // Off: any listen still open is over, and its deadline with it.
    _voiceEpoch++;
    _listening = false;
    _listenGuard?.cancel();
    _listenGuard = null;
  }

  /// Bumped whenever the conversation stops, so a listen still finishing
  /// from the one before knows it is stale.
  int _voiceEpoch = 0;
  bool _listening = false;

  /// True while the microphone is actually open for the user's words —
  /// not while the fast voice is still connecting (audit 2026-10-01: the
  /// label said Listening through a 7 s connect with no microphone).
  bool get micOpen =>
      _listening &&
      !_liveStarting &&
      (!_liveMode || (_liveMade?.listening ?? false));
  bool _turnRunning = false;
  int _turnGen = 0;
  int _hearFailures = 0;
  int _turnFailures = 0;

  /// "Bye" or end_conversation: the conversation closes once her last
  /// words have played.
  bool _endAfterTurn = false;

  /// The last sign of life: the owner speaking, or her answering.
  DateTime _lastLifeAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// A minute with nobody talking ends the conversation (owner,
  /// 2026-09-24: "when user don't respond for 1 min (silence) auto close
  /// it").
  static const quietClose = Duration(seconds: 60);

  /// Starts the conversation. False when it cannot (a phone call).
  Future<bool> _startVoice() async {
    if (_voiceOn) return true;
    if (PhoneStateGuard.instance.inCall) return false;
    AppLog.add('voice', 'conversation starts');
    // The model connection gets ready while the owner is still talking.
    unawaited(brain.warmUp());
    _voiceOn = true;
    _audioFocus(true);
    final epoch = ++_voiceEpoch;
    _hearFailures = 0;
    _turnFailures = 0;
    _endAfterTurn = false;
    _lastLifeAt = DateTime.now();
    _clearCaption();
    _resetTurn();
    // Where the owner is, for the turns to come (every turn carries it).
    unawaited(_refreshLocation());
    _setPhase(AssistantPhase.listening, silent: true);
    notifyListeners();
    final hello = _liveWanted ? null : _greeting;
    if (hello != null) {
      try {
        await hello.timeout(const Duration(seconds: 4));
      } catch (_) {}
    }
    if (epoch != _voiceEpoch) return _voiceOn;
    _maybeListen();
    return true;
  }

  /// MUSIC PAUSES WHILE WE TALK, and plays again after (2026-09-30). The
  /// microphone used to take the audio focus itself, and paused its capture
  /// for good whenever it lost it (a WhatsApp ping): the client's S24 Ultra
  /// sat on "Listening". The conversation holds it now, and a loss changes
  /// nothing (MainActivity "audioFocus").
  static const _device = MethodChannel('hari/device');
  void _audioFocus(bool on) {
    _device.invokeMethod<bool>(
        'audioFocus', {'on': on}).catchError((Object _) => false);
  }

  /// Lets go of everything the conversation holds: the listener, the turn,
  /// her voice, the barge-in microphone.
  Future<void> _stopVoice() async {
    final was = _voiceOn;
    _voiceOn = false;
    _voiceEpoch++;
    _listening = false;
    _sayEpoch++;
    greetingPlaying = false;
    unawaited(GreetingVoice.instance.stopOnCall());
    // Lines said by the phone's own voice have no speech stream to cancel.
    PhoneVoice.stop().ignore();
    _notes.clear();
    if (was) {
      AppLog.add('voice', 'conversation ends');
      _audioFocus(false);
      // Stop means the live socket is closed too. It will be warmed again
      // the next time the app comes to the foreground.
    }
    try {
      await _listenerMade?.cancel();
    } catch (_) {}
    try {
      await _brainMade?.cancel();
    } catch (_) {}
    try {
      await _speechMade?.cancel();
    } catch (_) {}
    try {
      await _player.stop();
    } catch (_) {}
    try {
      await _bargeMade?.stop();
    } catch (_) {}
    _liveMode = false;
    // A Live turn cut short by the end of the conversation is over too.
    if (_liveTurnRunning) _turnRunning = false;
    _liveTurnRunning = false;
    _liveGaveUp = false; // the next conversation tries the fast voice again
    _openingDue = false;
    _missedCheck = null;
    _liveQuiet?.cancel();
    _liveQuiet = null;
    _listenGuard?.cancel();
    _listenGuard = null;
    _doneTimer?.cancel();
    _doneTimer = null;
    _liveUser = null;
    _liveBubble = null;
    try {
      await _liveMade?.stop();
    } catch (_) {}
    micLevel = 0;
    partial = '';
    // THE NEXT TAP FINDS A SESSION WAITING (2026-10-06): standby keeps the
    // one just used; when there was none (the classic voice answered, or it
    // was discarded), one is warmed now instead of at the next tap.
    if (was && _foreground && _liveWanted) {
      unawaited(Future<void>.delayed(const Duration(milliseconds: 500), prewarmVoice));
    }
  }

  /// One listen of the phone's recogniser, at most (its own limit is 30 s).
  static const listenDeadline = Duration(seconds: 40);
  Timer? _listenGuard;

  static const sayAgainLine = 'Sorry, I did not catch that. Please say it again.';

  /// BARGE-IN: the owner talked over her (the microphone heard it) or
  /// tapped. She stops at once, the turn is dropped, and the conversation
  /// listens — the way a person stops when interrupted.
  Future<void> bargeIn() async {
    if (!_voiceOn && !_turnRunning && !_player.playing) return;
    AppLog.add('voice', 'barge-in');
    _sayEpoch++;
    _lastLifeAt = DateTime.now();
    if (_liveMode) await _liveMade?.interrupt();
    await _bargeMade?.stop();
    await _brainMade?.cancel();
    await _speechMade?.cancel();
    await _player.stop();
    replyComplete = true;
    activityLabel.value = null;
    if (_voiceOn) {
      _setPhase(AssistantPhase.listening, silent: true);
      // The dropped turn clears itself as its stream closes; that, or
      // this, opens the microphone.
      _maybeListen();
    } else if (phase.busy) {
      _setPhase(AssistantPhase.completed, silent: true);
    }
    notifyListeners();
  }

  void _onBargeIn() => unawaited(bargeIn());

  // ---------------- THE FAST VOICE'S TURNS ----------------

  /// The quiet minute, for a Live conversation (its microphone never
  /// stops, so the listening loop's own check never comes round).
  Timer? _liveQuiet;

  /// DONE is shown briefly, then LISTENING.
  Timer? _doneTimer;
  static const liveDoneHold = Duration(milliseconds: 450);

  /// This Live turn's bubbles: the owner's words and her reply, replaced
  /// as they grow.
  TranscriptEntry? _liveUser;
  TranscriptEntry? _liveBubble;

  /// The fast voice's microphone is being opened ([_listenLive]).
  bool _liveStarting = false;

  /// A Live turn is running (from THINKING until DONE).
  bool _liveTurnRunning = false;
  bool _liveTimedTranscript = false;

  /// Words that stop mid-thought: no sentence end, and ending on a word
  /// that needs another ("the", "about", "Dr.", "is", "to", "and").
  /// "What?", "Stop" and "Call Amma" are finished.
  @visibleForTesting
  static bool looksUnfinished(String words) {
    final w = words.trim();
    if (w.isEmpty) return true;
    final toks = w.split(RegExp(r'\s+'));
    final last = toks.last.toLowerCase().replaceAll(RegExp(r'[.,;:\-–]+$'), '');
    // "Dr." / "Mr." end nothing: the name is still to come.
    const titles = {'dr', 'mr', 'mrs', 'ms', 'prof', 'st'};
    if (titles.contains(last)) return true;
    if (RegExp(r'[.!?।]$').hasMatch(w)) return false;
    // Words that need another after them. Short openers ("He is", "What
    // is") hang on an auxiliary; a longer sentence ending on one ("tell
    // me what time it is") is whole.
    const auxiliaries = {
      'is',
      'are',
      'was',
      'were',
      'can',
      'could',
      'would',
      'should',
      'will'
    };
    if (auxiliaries.contains(last)) return toks.length <= 3;
    const hanging = {
      'the',
      'a',
      'an',
      'about',
      'to',
      'of',
      'for',
      'and',
      'or',
      'but',
      'with',
      'from',
      'into',
      'onto',
      'than',
      'as',
      'if',
      'my',
      'his',
      'her',
      'their',
      'our',
      'your',
    };
    return hanging.contains(last);
  }

  /// Live could not answer: the cascade does — the owner is never left
  /// without an answer, and nothing a tool did is done twice.
  // The classic voice's recorded turn, waiting for the server to name
  // the turn (record mode; see _uploadHeard).
  RecordedAudio? _heardAudio;
  DateTime? _heardAt;

  /// Sends the recorded turn for review under the server's turn id (the
  /// admin page matches audio to turns by it). Nothing on the hot path.
  void _uploadHeard(String? turnId) {
    final a = _heardAudio;
    final at = _heardAt;
    _heardAudio = null;
    _heardAt = null;
    if (a == null || turnId == null || turnId.isEmpty) return;
    unawaited(TurnAudioUploader.sendUser(turnId, at ?? DateTime.now(), a));
  }

  // ---------------- ONE TURN ----------------

  /// ONE BRAIN TURN, end to end, for every way in: the owner's words
  /// (spoken or typed), a panel's button, the app's own [SYSTEM] note, a
  /// photo. [speak] says the reply aloud (default: in voice mode).
  /// [fromOwner] false: the words are not shown as the owner's.
  Future<void> _runTurn(
    String text, {
    BrainMode mode = BrainMode.voice,
    bool? speak,
    AiAttachment? image,
    bool untrusted = false,
    bool shared = false,
    bool fromOwner = true,
  }) async {
    final words = text.trim();
    if (words.isEmpty && image == null) return;
    // Something typed while she answers on the fast voice: she stops.
    if (_liveMode && fromOwner) await _liveMade?.interrupt();
    if (_listening) await _stopListening();
    _sayEpoch++;
    final gen = ++_turnGen;
    _turnRunning = true;
    _lastLifeAt = DateTime.now();
    errorMessage = null;
    replyComplete = false;
    if (fromOwner) {
      // A NEW QUESTION RETIRES THE LAST ANSWER'S CARDS (and answers, or
      // moves on from, a question still on screen). The news and schedule
      // panels stay: the owner dismisses those.
      _clearAnswerCards();
      _retireConfirmation(words);
      transcript.add(TranscriptEntry(TranscriptRole.user, words));
      _captionLine('you', words);
      _maybeAskLocationFor(words);
      // A goodbye closes the conversation: she still answers this turn (so
      // she can say goodbye back), but the microphone does not reopen.
      if (isFarewell(words)) _endAfterTurn = true;
    }
    _setPhase(AssistantPhase.thinking, silent: true);
    // THE BARGE-IN MICROPHONE OPENS NOW, NOT WHEN SHE STARTS (voice audit,
    // 2026-09-30): while she is silent it learns the room's noise floor,
    // which it never did when it only ran while she spoke.
    if ((speak ?? mode == BrainMode.voice) &&
        _voiceOn &&
        _bargeWatchOn &&
        !speakerMuted &&
        _foreground &&
        !_liveMode) {
      unawaited(_barge.start(_onBargeIn));
    }
    TranscriptEntry? live;
    try {
      final events = brain.turn(
        text: words,
        mode: mode,
        image: image,
        untrusted: untrusted,
        shared: shared,
        speak: speak ?? mode == BrainMode.voice,
      );
      await for (final e in events) {
        if (gen != _turnGen) break;
        switch (e) {
          case BrainRouteChosen(:final route, :final reason, :final control):
            AppLog.add('brain', '${route.name} ($reason)'
                '${control == null ? '' : ' — ${control.summary} (${control.via})'}');
            // ONE ASSISTANT ON SCREEN (owner, 2026-11-01: "the user should
            // not be able to see the underlying agents"): no hand-off lane,
            // no agent name under the orb (the Manager persona was removed
            // on 2026-11-22: one personal assistant only).
            _agentClear?.cancel();
            agentControl.value = null;
          case BrainPartialText(:final text):
            _finishTools();
            if (phase == AssistantPhase.responding) {
              _setPhase(AssistantPhase.thinking, silent: true);
            }
            _captionLine('hari', text);
            live = _liveReply(live, text);
          case BrainToolCall(:final name, :final args):
            _toolStarted(name, args);
            if (phase != AssistantPhase.speaking) {
              _setPhase(AssistantPhase.responding, silent: true);
            }
          case BrainDeviceAction(:final tool, :final action, :final respond):
            unawaited(_performForBrain(tool, action, respond));
          case BrainNeedsConfirmation(:final tool, :final summary):
            // The reply asks "…?"; the owner's yes — spoken, typed or this
            // card's button — carries the approval on the next turn.
            pendingConfirmation = PendingConfirmation(
              action: tool,
              question: summary.trim().isEmpty ? null : summary.trim(),
            );
            HapticFeedback.mediumImpact();
          case final BrainFinalText fin:
            _uploadHeard(fin.turnId);
            _finishTools();
            live = _onFinal(fin, live);
          case BrainSpokenAudio():
            // Already queued on the player; the orb follows the player.
            break;
          case BrainError(:final code, :final message, :final fatal):
            _onBrainError(code, message, fatal);
        }
        _armWatchdog();
        notifyListeners();
      }
    } catch (e) {
      AppLog.add('brain', 'turn failed: $e');
    } finally {
      if (gen == _turnGen) {
        _turnRunning = false;
        _finishTools();
        activityLabel.value = null;
        _agentsDone();
        replyComplete = true;
        _afterTurn();
      }
    }
  }

  /// The assistant's bubble being written, replaced as the reply grows.
  TranscriptEntry _liveReply(
    TranscriptEntry? live,
    String text, {
    bool record = true,
  }) {
    final entry = TranscriptEntry(TranscriptRole.assistant, text);
    if (record) {
      final i = live == null ? -1 : transcript.lastIndexOf(live);
      if (i >= 0) {
        transcript[i] = entry;
      } else {
        transcript.add(entry);
      }
    }
    return entry;
  }

  TranscriptEntry? _onFinal(BrainFinalText e, TranscriptEntry? live) {
    connected = true;
    _turnFailures = 0;
    final text = e.text.trim();
    if (text.isEmpty) {
      // The model chose to stay silent (the words were not for it):
      // nothing shown, nothing said.
      if (live != null) transcript.remove(live);
      if (caption.value?.speaker == 'hari') caption.value = null;
      return null;
    }
    _captionLine('hari', text);
    _refreshBriefSoon();
    return _liveReply(live, text);
  }

  void _onBrainError(String code, String message, bool fatal) {
    AppLog.add('brain', 'error $code${fatal ? '' : ' (the reply stands)'}');
    if (code == 'offline') connected = false;
    if (!fatal) {
      if (code == 'tts' && !speakerMuted) AppFeedback.toast(message);
      return;
    }
    // The turn ended with no reply. In a conversation it is said on screen
    // and the conversation listens on — twice in a row, or a fault no
    // retry can fix (the app not allowed, the service off), and it stops.
    _turnFailures++;
    const permanent = {'not_enabled', 'denied', 'location'};
    if (_voiceOn && !permanent.contains(code) && _turnFailures < 2) {
      transcript.add(TranscriptEntry(TranscriptRole.assistant, message));
      _captionLine('hari', message);
      return;
    }
    if (_voiceOn) unawaited(_stopVoice());
    _setLocalError(message);
  }

  /// The tool the model is using, as a chip ("Checking the weather…").
  /// The turn's work is done: every agent ✓ for a moment, then the name
  /// and the lane go back to the assistant.
  void _agentsDone() {
    final held = agentControl.value;
    if (held == null || held.over) return;
    final turn = (
      control: held.control,
      running: null,
      done: {for (final a in held.control.agents) a.id},
      over: true,
      persona: held.persona,
    );
    agentControl.value = turn;
    _agentClear?.cancel();
    _agentClear = Timer(const Duration(milliseconds: 1600), () {
      if (identical(agentControl.value, turn)) agentControl.value = null;
    });
  }

  void _toolStarted(String tool, [Map<String, Object?> args = const {}]) {
    _finishTools();
    if (LocationService.locationTools.contains(tool)) {
      unawaited(_maybeAskLocation());
    }
    final label = _labelForTool(tool);
    activities.add(ToolActivity(tool: tool, label: label));
    activityLabel.value = label;
  }

  /// The tools before this point have reported back (the brain runs them
  /// one at a time): what they changed on this phone is brought up to date.
  void _finishTools() {
    for (final a in activities) {
      if (a.completed) continue;
      a.completed = true;
      // ARM THE ALARM NOW, NOT WHEN THE BRIEF NEXT REFRESHES: a reminder
      // set for a few seconds from now has to be armed in those seconds.
      if (_remindersTouchedBy(a.tool)) {
        unawaited(ReminderNotifications.instance.sync());
      }
    }
    if (activityLabel.value != null) activityLabel.value = null;
  }

  void _afterTurn() {
    _lastLifeAt = DateTime.now();
    if (_endAfterTurn) {
      _endAfterTurn = false;
      unawaited(_endWhenQuiet());
      return;
    }
    if (phase == AssistantPhase.thinking ||
        phase == AssistantPhase.responding ||
        (phase == AssistantPhase.speaking && !_player.playing)) {
      _setPhase(_voiceOn ? AssistantPhase.listening : AssistantPhase.completed,
          silent: true);
    }
    if (_voiceOn) {
      _maybeListen();
    } else {
      unawaited(_nextNote());
    }
  }

  /// "Bye": her farewell plays out, then the whole conversation closes —
  /// orb, overlay, microphone.
  Future<void> _endWhenQuiet() async {
    await _stopListening();
    try {
      await _player.drained().timeout(const Duration(seconds: 12));
    } catch (_) {}
    if (inlineVoice || _voiceOn || _conversationOpen) {
      await endInlineConversation();
    }
  }

  // ---------------- THE APP'S OWN NOTES ----------------

  /// [SYSTEM] notes waiting for a turn of their own.
  final _notes = <({String line, bool untrusted})>[];
  bool _notesRunning = false;

  /// [_tellModel] with [untrusted] (tests).
  @visibleForTesting
  Future<void> debugNote(String line, {bool untrusted = false}) =>
      _tellModel(line, untrusted: untrusted);

  /// A [SYSTEM] note about something the phone did.
  ///
  /// Said while a device action of a turn runs, it IS that action's outcome
  /// — the model hears it as the function's result, in the same turn.
  /// Outside a turn (a greeting, missed calls, a camera's reading, a call
  /// that ended, someone's message), it starts a turn of its own once the
  /// current one is over; [untrusted] marks someone else's words.
  Future<void> _tellModel(String line, {bool untrusted = false}) async {
    final reply = Zone.current[_deviceReplyKey];
    if (reply is _DeviceReply && !reply.answered) {
      reply.answer(DeviceOutcome(ok: !line.contains('ERROR'), detail: line));
      return;
    }
    _notes.add((line: line, untrusted: untrusted));
    await _nextNote();
  }

  Future<void> _nextNote() async {
    if (_notesRunning || _turnRunning || _notes.isEmpty) return;
    // A real phone call always wins: nothing is said over it — but the
    // news waits for the call to end instead of being thrown away (a
    // call's outcome arriving while they talk was lost, 2026-10-11).
    if (PhoneStateGuard.instance.inCall) {
      Timer(const Duration(seconds: 10), () => unawaited(_nextNote()));
      return;
    }
    if (_listening) {
      // The owner is mid-sentence: their turn first.
      if (partial.trim().isNotEmpty) return;
      await _stopListening();
    }
    _notesRunning = true;
    try {
      while (_notes.isNotEmpty && !_turnRunning) {
        final n = _notes.removeAt(0);
        await _runTurn(n.line,
            mode: BrainMode.voice, untrusted: n.untrusted, fromOwner: false);
        // One after another, never over each other.
        try {
          await _player.drained().timeout(const Duration(seconds: 30));
        } catch (_) {}
      }
    } finally {
      _notesRunning = false;
    }
    _maybeListen();
  }

  // ---------------- DEVICE ACTIONS ----------------

  static const _deviceReplyKey = #assistantDeviceReply;

  /// Flows that need the owner (the camera, a picker, a signature, a share
  /// sheet): the model is answered at once and the result follows as a
  /// turn of its own.
  static const _ownerFlows = {
    // A task inside another app: its result comes as the next message.
    'screen_task',
    'analyze_camera',
    'capture_document',
    'open_camera',
    'ask_about_image',
    'scan_business_card',
    'shortcut_run',
  };

  /// The most a device action may keep the model waiting (the brain gives
  /// up at 30 s); a longer one is answered "started" and reports later.
  static const _deviceAnswerWithin = Duration(seconds: 20);

  /// Performs a device action the brain handed over, through the same
  /// switch that always performed them, and ALWAYS answers — unanswered,
  /// the model waits 30 s. A [SYSTEM] note said while it runs is its
  /// outcome; a reported failure makes it a failure; otherwise it is done.
  Future<void> _performForBrain(
    String tool,
    Map<String, dynamic> action,
    void Function(DeviceOutcome outcome) respond,
  ) async {
    final reply = _DeviceReply(respond);
    final type = '${action['type'] ?? ''}';
    AppLog.add('brain', 'device action $type ($tool)');
    await runZoned(() async {
      try {
        final work = _onEvent(action);
        if (_ownerFlows.contains(type)) {
          reply.answer(const DeviceOutcome.ok('It is open on the phone and the '
              'owner is doing it now; its result comes as the next message. Do '
              'not say it is finished.'));
        }
        await work.timeout(_deviceAnswerWithin);
      } on TimeoutException {
        reply.answer(const DeviceOutcome.ok(
            'Started on the phone; its result comes as the next message.'));
      } catch (e) {
        AppLog.add('device', 'device action failed: $e');
        reply.answer(const DeviceOutcome.failed('The phone could not do it just now. Say so kindly in one short sentence and offer to try again — do not read out any technical details.'));
      }
      reply.answer(const DeviceOutcome.ok());
    }, zoneValues: {_deviceReplyKey: reply});
  }

  /// The account the current conversation belongs to. HomeShell calls
  /// [ensureFreshSession] on every appearance: after a sign-out and
  /// sign-in as someone else, the brain must not carry the previous
  /// account's conversation.
  String? _sessionUid;

  /// Nobody is signed in any more: stop listening and forget the
  /// conversation, so nothing of the previous account runs behind the
  /// login screen.
  Future<void> _onSignedOut() async {
    _forgetPerson();
    try {
      await leaveConversation();
    } catch (_) {}
    _brainMade?.reset();
    resetGreeting();
    _sessionUid = null;
  }

  /// Everything on screen or in memory that belongs to the person who just
  /// left: a draft, a picture, the day's plan, a text waiting to be sent.
  /// The engine outlives the account, so the next one saw them (2026-12-24).
  void _forgetPerson() {
    _pendingSms = null;
    _localCallFlow = false;
    transcript.clear();
    partial = '';
    scheduleItems = const [];
    newsItems = const [];
    newsTopic = '';
    _closedNews = const [];
    _closedNewsTopic = '';
    AssistantRole.current.value = null;
    _resetTurn();
  }

  Future<void> ensureFreshSession() async {
    final uid = AuthService.instance.user?.id.toString();
    if (uid == null) return;
    if (_sessionUid == null || _sessionUid == uid) {
      _sessionUid = uid;
      return;
    }
    AppLog.add('engine', 'account changed — a new conversation');
    _sessionUid = uid;
    _forgetPerson();
    await leaveConversation();
    _brainMade?.reset();
    resetGreeting();
  }

  /// The owner LEFT the conversation — back on Home, among the calendar and
  /// cards, nothing may keep listening or talking. Reopening starts
  /// everything fresh.
  Future<void> leaveConversation() async {
    // No start or stop chime (owner, 2026-12-17): the orb shows it.
    _idleStop?.cancel();
    _idleStop = null;
    _conversationOpen = false;
    inlineVoice = false;
    _endAfterTurn = false;
    // Every way a conversation ends comes through here.
    _endBubbleTalk();
    // MUTE BELONGS TO THE CONVERSATION THAT SET IT: the only unmute control
    // lives in the voice overlay.
    if (speakerMuted) setSpeakerMuted(false);
    // Typing pauses the mic; the pause never outlives the conversation.
    _typing = false;
    // Web results belong to the conversation they answered.
    searchQuery = null;
    searchResults = const [];
    translatorActive = false; // the interpreter never outlives the screen
    _clearCaption();
    activityLabel.value = null;
    _announceEpoch++; // any message readout in flight stops at its next line
    // THE SCREEN GOES FIRST (client, 2026-10-01: "Listening" stayed on
    // after the tap). The phase used to turn idle only after the voice had
    // stopped, and that stop waits on the microphone and the session — on
    // a bad link, for many seconds — while the overlay still said
    // Listening and a second tap read as "stop" again.
    micLevel = 0;
    if (phase != AssistantPhase.idle) {
      _setPhase(AssistantPhase.idle, silent: true);
    }
    notifyListeners();
    await _stopVoice();
    micLevel = 0;
    if (phase != AssistantPhase.idle) {
      _setPhase(AssistantPhase.idle, silent: true);
    }
    notifyListeners();
  }

  // ---------------- OPENING GREETING ----------------

  /// True once the owner has opened the conversation this app run. The
  /// greeting is gated on it, so nothing can make the phone start talking
  /// out of nowhere while they are on the dashboard.
  bool _conversationOpen = false;

  /// The user's display name, supplied by the screen once it is known.
  String? greetingName;

  /// How the owner is addressed (owner, 2026-09-23: "should say hello
  /// Sir, and give more respect"; 2026-09-24: "don't call them ji, call
  /// them Sir"). Ma'am when the profile says female, Sir otherwise — never
  /// "<name> ji". The server tells the model the same thing, so the voice
  /// and this greeting never disagree.
  /// The opening line (2026-10-06): "Hello Madam." when the profile says
  /// female, "Hello Sir." otherwise. The realtime voice is told the same line in greet().
  static String openingLine({String? gender}) =>
      (gender ?? '').trim().toLowerCase() == 'female' ? 'Hello Madam.' : 'Hello Sir.';

  String get _openingLine => openingLine(gender: AuthService.instance.user?.gender);

  static String honorific({String? name, String? gender}) {
    return (gender ?? '').trim().toLowerCase() == 'female' ? "Ma'am" : 'Sir';
  }

  /// Resets the greeting clock — used when a DIFFERENT user signs in, so
  /// the next person is greeted properly.
  void resetGreeting() =>
      _lastGreetedAt = DateTime.fromMillisecondsSinceEpoch(0);

  // ---------------- GOODBYE ----------------

  /// Phrases that close the conversation. Deliberately conservative: the
  /// phrase must END the utterance (allowing trailing filler like "then",
  /// "thanks", "for now") and the utterance must be short. That way "see
  /// you at the clinic tomorrow" or "that's all right, continue" keep the
  /// conversation going, while "okay goodbye" ends it.
  static final RegExp _farewellRx = RegExp(
    r"\b(bye|bye bye|goodbye|good bye|good night|goodnight|see you|see ya|"
    r"talk (to you )?later|catch you later|that'?s all|thats all|that'?s it|"
    r"nothing else|no more questions|i'?m done|we'?re done|stop listening|"
    r"stop it|that will be all)"
    r"(?:\s+(hari|harry|then|now|dear|ok|okay|thanks|thank you|please|bye|"
    r"later|for now))*\s*$",
    caseSensitive: false,
  );

  /// Farewells in the other languages the assistant speaks.
  static final RegExp _farewellNativeRx = RegExp(
    r"अलविदा|फिर मिलेंगे|बाय|बस इतना|ಬೈ|ಸಾಕು|ಹೋಗ್ತೀನಿ|ಮುಗಿಯಿತು|"
    r"போதும்|பிறகு பார்க்கலாம்|సరిపోతుంది|వెళ్తాను",
  );

  static bool isFarewell(String text) {
    var t = text.trim().toLowerCase();
    t = t.replaceAll(RegExp(r'[.!?,;।]+$'), '').trim();
    if (t.isEmpty) return false;
    // Sign-offs are short; a long sentence that merely contains "see you"
    // is not the user ending the conversation.
    if (t.split(RegExp(r'\s+')).length > 8) return false;
    return _farewellRx.hasMatch(t) || _farewellNativeRx.hasMatch(t);
  }

  // ---------------- ASKED FROM A SCREEN ----------------

  /// The same canned request sent twice, a second apart (a double-tapped
  /// "Brief me") read the whole agenda out twice. Keyed on the TEXT:
  /// asking two different things in quick succession is legitimate.
  String? _lastAsk;
  DateTime _lastAskAt = DateTime.fromMillisecondsSinceEpoch(0);
  static const _askDedupeWindow = Duration(seconds: 4);

  /// Ask the assistant something on the owner's behalf (a panel's button:
  /// "Brief me", "Listen", "Tell me about Ravi"): one turn, answered out
  /// loud — a button tap and a spoken request are the same thing to the
  /// rest of the system.
  Future<void> askAssistant(String text) async {
    final t = text.trim();
    if (t.isEmpty) return;
    final now = DateTime.now();
    if (t == _lastAsk && now.difference(_lastAskAt) < _askDedupeWindow) {
      AppLog.add('ask',
          'ignored a repeat of "${t.length > 40 ? '${t.substring(0, 40)}…' : t}"');
      return;
    }
    _lastAsk = t;
    _lastAskAt = now;
    await _runTurn(t, mode: BrainMode.voice);
  }

  /// AGENT-TO-AGENT DELIVERY, spoken half. Fetches this user's unread
  /// agent messages and has the assistant SAY them ("Dhanush said: …").
  /// Called by the push listeners (foreground arrival, notification tap,
  /// cold start from a notification). Marked read immediately, so a
  /// conversation that starts later does not announce them a second time.
  bool _announcing = false;

  /// Bumped by leaveConversation — the readout checks it between messages
  /// so unread items 2 and 3 don't keep speaking over Home.
  int _announceEpoch = 0;

  Future<void> announceIncomingMessages() async {
    if (_announcing) return;
    _announcing = true;
    final epoch = _announceEpoch;
    try {
      // On a cold start from a notification tap the auth session may not
      // be loaded yet — wait for it briefly rather than fetching as nobody.
      for (var i = 0; i < 20 && ApiService.sessionToken == null; i++) {
        await Future.delayed(const Duration(milliseconds: 500));
      }
      final j = await ApiService.getJson('/messages/unread');
      final list = (j?['messages'] as List?)
              ?.whereType<Map<String, dynamic>>()
              // Messages with avatar media are delivered VISUALLY by the
              // popup (AvatarMessageService) — speaking them here would
              // both double-deliver and mark them read before the popup
              // ever saw them.
              .where((m) => (m['media'] ?? '') == '')
              .toList() ??
          const [];
      if (list.isEmpty) return;
      await ApiService.sendJson('/messages/read', body: {
        'ids': [for (final m in list) m['id']]
      });

      // A personal relay, not a readout: "Hey Allen, Dhanush said: …".
      final meFull =
          (greetingName ?? AuthService.instance.user?.name ?? '').trim();
      final me = meFull.isEmpty ? '' : meFull.split(RegExp(r'\s+')).first;
      final hey = me.isEmpty ? 'Hey,' : 'Hey $me,';
      final lines = [
        for (final m in list)
          '$hey ${(m['from'] as String? ?? 'Someone').split(RegExp(r'\s+')).first}'
              // auto = composed by the other person's assistant — never put
              // words in the person's own mouth.
              '${m['auto'] == true ? "'s assistant" : ''} '
              'said: ${m['message'] ?? ''}'
      ];
      if (_voiceOn || _turnRunning) {
        // A conversation is running: the assistant delivers them in it —
        // someone else's words, so the turn is marked untrusted (nothing is
        // saved, sent or paid because a message asks).
        await _tellModel(
            '[SYSTEM] New message${lines.length > 1 ? 's' : ''} just arrived. '
            'Read to me now, naming each sender: ${lines.join(' | ')}',
            untrusted: true);
        return;
      }
      // No conversation: read out as they are, in her voice, no model.
      for (final line in lines) {
        if (epoch != _announceEpoch) return; // user left — stop talking
        transcript.add(TranscriptEntry(TranscriptRole.assistant, line));
        notifyListeners();
        await _speakDirect(line);
      }
    } catch (_) {
      // A failed announce keeps the message unread-safe: worst case the
      // brief still shows it and the next conversation says it.
    } finally {
      _announcing = false;
    }
  }

  /// The SMS waiting on the confirmation card (SEC-H5).
  ({String to, String who, String message})? _pendingSms;

  static final _saidNo = RegExp(
      r"^(?:no|nope|cancel|stop|don'?t|do not|never mind|nahi|mat|beda)\b",
      caseSensitive: false);

  /// New words from the owner retire the question on screen, except an SMS
  /// waiting for its tap: "yes, send it" used to take the card away, so
  /// nothing was sent and nothing was left to tap (2026-12-24). A spoken no
  /// drops it; only the tap ever sends it.
  @visibleForTesting
  void debugRetireConfirmation(String words) => _retireConfirmation(words);

  @visibleForTesting
  void debugForgetPerson() => _forgetPerson();

  void _retireConfirmation(String words) {
    if (_pendingSms != null &&
        pendingConfirmation?.action == 'send_sms' &&
        !_saidNo.hasMatch(words.trim())) {
      return;
    }
    _pendingSms = null;
    pendingConfirmation = null;
  }

  /// Why the assistant may not text [to] at all, or null when it may:
  /// short codes and premium-rate numbers are refused outright (SEC-H5).
  @visibleForTesting
  static String? smsRefusal(String to) {
    final digits = to.replaceAll(RegExp(r'[\s\-().]'), '');
    if (!RegExp(r'^\+?\d+$').hasMatch(digits)) return 'that is not a phone number';
    final bare = digits.startsWith('+') ? digits.substring(1) : digits;
    if (bare.length < 10) return 'short codes cannot be texted by the assistant';
    // Premium-rate ranges: India 1900/1901, international +900-style.
    final national = bare.startsWith('91') && bare.length == 12 ? bare.substring(2) : bare;
    if (national.startsWith('1900') || national.startsWith('1901') || national.startsWith('900')) {
      return 'premium-rate numbers cannot be texted by the assistant';
    }
    return null;
  }

  /// Sends the SMS the owner confirmed. The REAL result is recorded and,
  /// on failure, spoken: silence on an error would be a lie.
  Future<void> _sendSms(String to, String who, String msg) async {
    final err = await SmsService.instance.send(to, msg);
    final ok = err == null;
    AppFeedback.toast(ok
        ? (kPlayStoreBuild
            ? 'Your message to $who is ready. Please tap Send.'
            : 'Text message sent to $who.')
        : "Unable to send a text message to $who: $err.");
    try {
      await ApiService.sendJson('/outcomes', method: 'POST', body: {
        'kind': 'message',
        'target': who,
        'status': ok ? 'completed' : 'failed',
        if (!ok) 'reason': err,
        'detail': 'SMS',
      });
    } catch (_) {}
    await _tellModel(ok
        ? '[SYSTEM] I confirmed, and the text to $who was '
            '${kPlayStoreBuild ? 'opened in the messaging app for me to send' : 'sent'}. '
            'Acknowledge briefly.'
        : '[SYSTEM] ERROR: the SMS to $who FAILED — $err. It was NOT '
            'sent; tell me plainly and suggest fixing the permission '
            'or trying again.');
  }

  /// Confirmation card buttons.
  Future<void> confirm(bool approved) async {
    final pending = pendingConfirmation;
    pendingConfirmation = null;
    final sms = _pendingSms;
    _pendingSms = null;
    notifyListeners();
    HapticFeedback.selectionClick();

    // An SMS the assistant started (SEC-H5): sent only on this tap.
    if (sms != null && pending?.action == 'send_sms') {
      if (approved) {
        await _sendSms(sms.to, sms.who, sms.message);
      } else {
        AppFeedback.toast('The text message to ${sms.who} was not sent.');
        await _tellModel('[SYSTEM] I declined the text message to ${sms.who}; '
            'it was NOT sent. Acknowledge briefly.');
      }
      return;
    }

    // An on-device call flow: dial (or drop) here, and say what happened.
    if (_localCallFlow) {
      _localCallFlow = false;
      final who = pending?.contact?.name ?? 'them';
      if (approved && (pending?.contact?.phone.isNotEmpty ?? false)) {
        await _dialAndReport(pending!.contact!);
      } else {
        await _tellModel(
            '[SYSTEM] I declined the call to $who. Acknowledge briefly.');
      }
      return;
    }
    // The server is waiting for the owner's yes: the card's button IS that
    // answer, and the approval rides on this turn only when it says yes.
    await _runTurn(approved ? 'Yes' : 'No',
        mode: _voiceOn ? BrainMode.voice : BrainMode.chat, speak: true);
  }

  /// Ambiguous-contact card selection.
  Future<void> chooseContact(ContactMatch m) async {
    ambiguousContacts = const [];
    notifyListeners();
    // The owner's tap on the pick IS the choice — act on it (relay or
    // direct dial).
    if (_localCallFlow) {
      _localCallFlow = false;
      await _actOnResolvedCall(m);
      return;
    }
    // No call is waiting on it here: the name goes to the assistant as the
    // owner's answer.
    await _runTurn(m.name,
        mode: _voiceOn ? BrainMode.voice : BrainMode.chat, speak: true);
  }

  /// Cancel whatever is in flight: the turn, her voice, a card waiting on
  /// a tap. A conversation that is running listens again.
  Future<void> cancelAction() async {
    _localCallFlow = false;
    _pendingSms = null;
    pendingConfirmation = null;
    ambiguousContacts = const [];
    _sayEpoch++;
    await _brainMade?.cancel();
    await _speechMade?.cancel();
    await _player.stop();
    activityLabel.value = null;
    _setPhase(_voiceOn ? AssistantPhase.listening : AssistantPhase.idle);
    _maybeListen();
  }

  void dismissError() {
    errorMessage = null;
    if (phase == AssistantPhase.error) phase = AssistantPhase.idle;
    notifyListeners();
  }

  // ---------------- DEVICE ACTIONS: WHAT THE PHONE DOES ----------------

  /// Hands an action to the engine as if the brain had (tests).
  @visibleForTesting
  void debugHandleEvent(Map<String, dynamic> e) => unawaited(_onEvent(e));

  // ---------------- THE CAMERA AND PICTURES ----------------

  /// A photo from the camera or the gallery; null when the owner closed it.
  /// Throws when it would not open.
  static Future<XFile?> _pick(ImageSource source, {int quality = 82}) =>
      ImagePicker().pickImage(
        source: source,
        maxWidth: 1920,
        maxHeight: 1920,
        imageQuality: quality,
      );

  /// THE "+" IN THE TYPE BAR (owner, 2026-09-30: "need one + icon there
  /// itself to upload or click images to ask my assistant"): a photo from
  /// the camera or the gallery, with whatever was typed as the question —
  /// one turn, answered out loud while the conversation is on. The
  /// microphone is held shut while the picker is up. False when the
  /// picker or the photo failed (the bar says so); true otherwise, closed
  /// without choosing included.
  Future<bool> askWithPhoto(ImageSource source, {String question = ''}) async {
    XFile? shot;
    try {
      shot = await holdMicDuring(() => _pick(source));
    } catch (e) {
      AppLog.add('vision', 'picker failed: $e');
      return false;
    }
    if (shot == null) return true;
    Uint8List bytes;
    try {
      bytes = await shot.readAsBytes();
    } catch (e) {
      AppLog.add('vision', 'photo unreadable: $e');
      return false;
    }
    final mime =
        shot.path.toLowerCase().endsWith('.png') ? 'image/png' : 'image/jpeg';
    final image = AiAttachment(
        kind: 'image', mimeType: mime, bytes: bytes, path: shot.path);
    final ask =
        question.trim().isEmpty ? 'What is in this picture?' : question.trim();
    await _runTurn(ask,
        mode: BrainMode.chat, speak: _voiceOn || inlineVoice, image: image);
    return true;
  }

  /// THE EVENT IN THE PICTURE, as one tap (build 2026-09-27's card, now
  /// filled by the model that saw the picture): offered to the cloud model
  /// only during a picked picture's turn.
  late final LocalTool _eventCardTool = LocalTool(
    spec: const AiToolSpec(
      name: 'offer_event_card',
      description: 'Call this when the picture shows an upcoming event (an '
          'invitation, a ticket, a booking, an appointment). It puts a card on '
          "the owner's screen that sets a reminder or adds the event to their "
          'phone calendar in one tap. Work out the date from today\'s date. '
          'Mention the card in a few words.',
      parameters: {
        'type': 'object',
        'properties': {
          'title': {'type': 'string', 'description': 'What the event is.'},
          'startIso': {
            'type': 'string',
            'description':
                'When it starts: ISO 8601 with the time zone offset.',
          },
          'endIso': {
            'type': 'string',
            'description': 'When it ends, if the picture says (ISO 8601).',
          },
          'location': {
            'type': 'string',
            'description': 'Where, if the picture says.'
          },
        },
        'required': ['title', 'startIso'],
      },
    ),
    handler: (call) async {
      final event = VisionAction.fromJson({...call.args, 'type': 'calendar'});
      if (event == null || !event.isUpcoming()) {
        return const LocalToolResult.failed(
            'That is not an upcoming event with a date.');
      }
      seenEvent = event;
      notifyListeners();
      return LocalToolResult(result: {
        'shown': true,
        'when': event.whenLabel(withYear: true),
      });
    },
  );

  /// Holds the microphone shut while [body] owns the screen — a picker, a
  /// signature pad — so the next turn is not shutter noise or a pen on
  /// glass. The conversation listens again when it is over.
  Future<T> holdMicDuring<T>(Future<T> Function() body) async {
    final wasHeld = _deviceFlowActive;
    _deviceFlowActive = true;
    if (!wasHeld) await _stopListening();
    try {
      return await body();
    } finally {
      if (!wasHeld) {
        _deviceFlowActive = false;
        _maybeListen();
      }
    }
  }

  /// True while a call flow is being handled entirely ON-DEVICE (live
  /// mode). confirm()/chooseContact() then act locally instead of posting
  /// to the SSE session, which knows nothing about this flow.
  bool _localCallFlow = false;

  /// The message to deliver / question to ask on the current local call
  /// flow ("call X and tell him …"), and whether the server can place the
  /// call itself (agent relay) so the user never has to talk.
  String? _localCallTask;
  bool _localCallAgentAvailable = false;

  /// How to place the pending call: 'phone' (normal), 'whatsapp' or
  /// 'whatsapp_video'. Set ONLY from what the user actually said — the
  /// two kinds of call are never substituted for each other.
  String _localCallVia = 'phone';
  int _localCallRetryTimes = 0;
  int _localCallRetryGap = 0;
  String? _localCallTone;

  String? _localCallVoice;

  /// The language the relayed message is to be spoken in ('ml' for
  /// Malayalam…), as the server worked it out when the user confirmed the
  /// read-back (2026-09-26). Null: the usual.
  String? _localCallLanguage;

  /// Do Not Disturb access is asked for once per app run, IN the app first:
  /// Android's own page is a long list of every app, and dropping the owner
  /// there unannounced (2026-09-27) left him lost in Settings. He chooses;
  /// the switch on that page is always flipped by him, never for him.
  /// Returns true when Android's page was opened.
  bool _dndAccessAsked = false;

  /// True while the user is deliberately in ANOTHER app because we sent
  /// them there (Instagram, a map, a web page).
  bool _leftForExternalApp = false;
  DateTime? _backgroundedAt;

  /// Is the app actually on the user's screen right now?
  ///
  /// NOTHING THAT MAKES A SOUND OR OPENS A MICROPHONE MAY RUN WHEN THIS
  /// IS FALSE. He heard the listening chime twice while using WhatsApp,
  /// having never opened the assistant (2026-09-20).
  bool _foreground = true;

  /// The app's own window is on screen (the lifecycle alone). _foreground
  /// is this OR a conversation the owner started from the floating mic.
  bool _appVisible = true;

  /// A conversation the owner started by tapping the FLOATING MIC over
  /// another app (2026-10-19, owner: "when I click that, let it respond —
  /// don't open the app"). The bubble is on screen and the tap is the
  /// gesture, so for exactly as long as this conversation lasts the
  /// assistant counts as looked at (_foreground): it may speak and listen
  /// over the other app. It ends with the conversation (leaveConversation:
  /// a tap, "bye", the quiet minute, a call), and _foreground returns to
  /// the app's own state. Nothing else changes what _foreground means.
  bool _bubbleTalk = false;
  bool get bubbleTalk => _bubbleTalk;

  /// The floating mic was tapped. Same rule as the orb: one tap stops
  /// anything running, otherwise it starts. Returns 'started' or 'stopped'.
  Future<String> bubbleTap() async {
    final running = _starting ||
        inlineVoice ||
        liveActive ||
        (phase != AssistantPhase.idle && phase != AssistantPhase.completed);
    AppLog.add('bubble', running ? 'tap → stop' : 'tap → start');
    if (running) {
      await endInlineConversation();
      _endBubbleTalk();
      return 'stopped';
    }
    if (PhoneStateGuard.instance.inCall) return 'stopped';
    _bubbleTalk = true;
    _foreground = true;
    _player.muted = speakerMuted;
    notifyListeners();
    try {
      await beginInlineConversation(name: AuthService.instance.user?.name);
    } catch (e) {
      AppLog.add('bubble', 'start failed: $e');
      _endBubbleTalk();
      return 'stopped';
    }
    // A start that did not take (cancelled, refused) leaves no conversation.
    if (!_bubbleTalk) return 'stopped';
    return 'started';
  }

  void _endBubbleTalk() {
    if (!_bubbleTalk) return;
    _bubbleTalk = false;
    _foreground = _appVisible;
    if (!_foreground) _player.muted = true;
    unawaited(OverlayBridge.bubbleTalkEnded());
    notifyListeners();
  }

  /// The app went to the background: GO QUIET THE INSTANT IT LEAVES THE
  /// SCREEN — her voice stops mid-word and nothing listens (a phone in a
  /// pocket must not be listening to a conversation). A turn still being
  /// answered finishes silently; the conversation itself is left alone,
  /// so a caller back in two seconds finds it still there.
  void onAppPaused() {
    _appVisible = false;
    // The app left while a bubble conversation was going (it was opened
    // mid-talk): the usual rule applies — go quiet.
    if (_bubbleTalk) {
      _bubbleTalk = false;
      unawaited(OverlayBridge.bubbleTalkEnded());
    }
    _foreground = false;
    _backgroundedAt = DateTime.now();
    // Location is only kept current while the app is on screen.
    _locationTicker?.cancel();
    _locationTicker = null;
    _sayEpoch++;
    _player.muted = true;
    unawaited(_player.stop().catchError((_) {}));
    unawaited(_bargeMade?.stop());
    if (_listening) unawaited(_stopListening());
  }

  /// The app came back to the foreground.
  Future<void> onAppResumed() async {
    // FIRST LINE, BEFORE ANY EARLY RETURN: a false left here would silence
    // every later sound for the rest of the app's life.
    _foreground = true;
    _appVisible = true;
    _player.muted = speakerMuted;
    // Back from the chat the shortcut opened: carry on with its next step.
    unawaited(ShortcutRunner.instance.resumePending(shortcutPorts));
    // Back on screen: where the owner is now (and every 5 minutes from
    // here), and any calls missed while they were away — for the card.
    _startLocationTicker();
    unawaited(_refreshLocation());
    unawaited(MissedCallsService.instance.check());
    final pausedAt = _backgroundedAt;
    final away =
        pausedAt == null ? Duration.zero : DateTime.now().difference(pausedAt);
    _backgroundedAt = null;
    final wasExternal = _leftForExternalApp;
    _leftForExternalApp = false;
    // THE VOICE SESSION THAT WAITED WHILE THE APP WAS AWAY MAY BE GONE
    // (2026-12-08, the client: "after closing and reopening, it breaks"):
    // it is asked for a sign of life, and replaced if it does not answer,
    // before anybody speaks to it (LiveVoice.verify).
    final Future<bool>? alive = pausedAt != null && away >= liveCheckAfter && _liveWanted
        ? _liveMade?.verify().catchError((Object _) => false)
        : null;
    if (!_conversationOpen && !inlineVoice) return;
    // A resume with no matching pause is a UI flicker (a dialog, a
    // permission sheet), not a trip to another app.
    if (pausedAt == null) return;
    // WE SENT THEM SOMEWHERE ELSE, SO THE CONVERSATION IS OVER (his
    // report, 2026-09-21: back from the page he was sent to, the orb
    // should be a mic again, not a conversation). No chime: returning to
    // the app is not a gesture.
    if (wasExternal && away.inMilliseconds >= 800) {
      AppLog.add('voice', 'returned from another app — conversation ended');
      await leaveConversation();
      notifyListeners();
      return;
    }
    // Otherwise the conversation simply listens again — silently: it talks
    // only when the owner does. On a session known to be there: the check
    // above takes a moment when it is, a few seconds when it has to be
    // replaced.
    if (alive != null) await alive;
    _maybeListen();
  }

  /// Away this long, the waiting voice session is checked on the way back.
  static const liveCheckAfter = Duration(seconds: 5);

  /// Records the true result of a call attempt on the account, so "did my
  /// call to Allen go through?" and the admin panel both see the same fact.
  Future<void> _reportCallResult(String who, String status,
      {String reason = ''}) async {
    try {
      await ApiService.sendJson('/outcomes', method: 'POST', body: {
        'kind': 'call',
        'target': who,
        'status': status,
        if (reason.isNotEmpty) 'reason': reason,
      });
    } catch (_) {}
  }

  // ---------------- helpers ----------------

  /// Opens a provider deep link (Swiggy, Uber, …) and NEVER fails silently.
  ///
  /// The server wraps Android links as `intent://…;package=…;
  /// S.browser_fallback_url=…;end`, which url_launcher cannot always
  /// resolve — historically this call was fire-and-forget, so "order a
  /// biryani" could end with nothing on screen and no error anywhere.
  /// Now: try the intent as-is, then the https link into the provider's
  /// own app, then the browser — and if ALL of that fails, say so out
  /// loud instead of leaving the user waiting for food that isn't coming.
  /// A SAVED DOCUMENT IS NEVER A WEB PAGE.
  ///
  /// /docs/<id>/file needs the session token, so handing it to a browser
  /// produces "sign in required" — which is exactly what happened when
  /// the assistant was asked to open a metro map it had just saved
  /// (2026-09-20). The model builds that URL itself from context, so the
  /// guard belongs here, where every path converges, rather than in a
  /// prompt it might not follow. Returns the id when the URL is one of
  /// ours, so the caller can open it properly instead.
  static int? _ourDocumentId(String url) {
    if (!url.startsWith(ApiService.baseUrl)) return null;
    final m = RegExp(r'/docs/(\d+)/file').firstMatch(url);
    return m == null ? null : int.tryParse(m.group(1)!);
  }

  /// SOMETHING SHARED IN FROM ANOTHER APP, with the owner's choice of what
  /// to do with it ("Add to shopping list", build 124): one turn, answered
  /// out loud like a panel's button. What was shared is outside content,
  /// so the turn is untrusted — nothing is sent, paid or changed because
  /// the shared words ask.
  Future<void> askAboutShared(String text, {AiAttachment? image}) async {
    final t = text.trim();
    if (t.isEmpty && image == null) return;
    // After a turn already under way, never instead of it.
    for (var i = 0; i < 100 && _turnRunning; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    await _runTurn(t,
        mode: BrainMode.voice,
        image: image,
        untrusted: true,
        shared: true,
        fromOwner: false);
  }

  /// Performs one device action as if the server had just sent it — the
  /// shortcut runner's hands. Every action keeps its own honest reporting.
  Future<void> performDeviceAction(Map<String, dynamic> action) =>
      _onEvent(action);

  /// The shortcut runner's view of this app.
  late final ShortcutPorts shortcutPorts = _EngineShortcutPorts(this);

  /// A device action failed. Inside a turn, the action it belongs to is
  /// answered as a failure (the model says so; the server's record of the
  /// turn carries the outcome); outside one, it is logged.
  void _reportDeviceFailure(String tool,
      {String target = '', String reason = ''}) {
    AppLog.add('device',
        '$tool failed${target.isEmpty ? '' : ' ($target)'}${reason.isEmpty ? '' : ': $reason'}');
    final reply = Zone.current[_deviceReplyKey];
    if (reply is _DeviceReply) {
      reply.failed ??=
          'the phone could not do it${reason.isEmpty ? '' : ': $reason'}';
    }
  }

  void dismissGeneratedImage() {
    generatedImage = null;
    generatedImagePrompt = '';
    notifyListeners();
  }

  /// User closed the web results.
  void dismissSearchResults() {
    if (searchResults.isEmpty && searchQuery == null) return;
    searchQuery = null;
    searchResults = const [];
    notifyListeners();
  }

  /// User closed the written-piece reader card.
  void dismissPresentedText() {
    presentedTitle = null;
    presentedText = null;
    notifyListeners();
  }

  /// User closed the event card without acting on it.
  void dismissSeenEvent() {
    if (seenEvent == null) return;
    seenEvent = null;
    notifyListeners();
  }

  /// "Remind me" on the event card: an ordinary reminder at the event's
  /// time, the same one the Reminders screen makes. True when it was set.
  Future<bool> remindSeenEvent() async {
    final e = seenEvent;
    if (e == null || e.start == null) return false;
    try {
      await ApiService.createReminder(e.title, e.start);
      if (identical(seenEvent, e)) seenEvent = null;
      notifyListeners();
      AppFeedback.toast('Reminder created: ${e.title}, ${e.whenLabel()}.',
          tone: FeedbackTone.success);
      return true;
    } catch (err) {
      AppLog.add('vision', 'reminder from the picture failed: $err');
      AppFeedback.toast("Unable to create the reminder. Please try again.");
      return false;
    }
  }

  /// "Add to calendar" on the event card: into the phone's own calendar.
  Future<bool> calendarSeenEvent() async {
    final e = seenEvent;
    if (e == null || e.start == null) return false;
    final ok = await PhoneCalendar.addEvent(
        title: e.title, start: e.start!, durationMin: e.durationMin);
    if (ok) {
      if (identical(seenEvent, e)) seenEvent = null;
      notifyListeners();
      AppFeedback.toast(
          'Added to your calendar: ${e.title}, ${e.whenLabel()}.',
          tone: FeedbackTone.success);
    } else {
      AppFeedback.toast("Unable to add the event to your calendar. Please allow calendar "
          'access, or use Set Reminder.');
    }
    return ok;
  }

  /// The cards that belong to ONE answer — cleared when the next question
  /// starts. Separate from _resetTurn, which also tears down turn state
  /// that a live session manages itself.
  void _clearAnswerCards() {
    if (searchResults.isEmpty &&
        documentCards.isEmpty &&
        presentedText == null &&
        generatedImage == null) {
      return;
    }
    searchQuery = null;
    searchResults = const [];
    documentCards = const [];
    presentedTitle = null;
    presentedText = null;
    generatedImage = null;
    generatedImagePrompt = '';
    notifyListeners();
  }

  void _resetTurn() {
    errorMessage = null;
    searchQuery = null;
    searchResults = const [];
    documentCards = const [];
    generatedImage = null;
    generatedImagePrompt = '';
    presentedTitle = null;
    presentedText = null;
    foundContact = null;
    ambiguousContacts = const [];
    pendingConfirmation = null;
    seenEvent = null;
    callStatus = null;
    activities.clear();
    activityLabel.value = null;
    notifyListeners();
  }

  void _setPhase(AssistantPhase p, {bool silent = false}) {
    phase = p;
    _armWatchdog();
    _armIdleStop(p);
    notifyListeners();
    if (!silent) _haptic(p);
  }

  /// A SESSION THAT NOBODY IS TALKING TO ENDS ITSELF: a minute after the
  /// last turn completed with the conversation resting (not listening),
  /// the inline session closes on its own; any real activity re-arms the
  /// clock. The listening loop has its own quiet minute ([quietClose]).
  Timer? _idleStop;
  static const _idleStopAfter = Duration(seconds: 60);

  void _armIdleStop(AssistantPhase p) {
    _idleStop?.cancel();
    _idleStop = null;
    if (!inlineVoice || !liveActive) return;
    if (p != AssistantPhase.idle && p != AssistantPhase.completed) return;
    // Someone with the keyboard open is not "nobody" (tester run,
    // 2026-10-01: the session closed under a typist as "a minute of quiet").
    if (_typing) return;
    _idleStop = Timer(_idleStopAfter, () {
      if (!inlineVoice || !liveActive || _typing) return;
      if (phase != AssistantPhase.idle && phase != AssistantPhase.completed) {
        return;
      }
      if (_sessionWaiting) return;
      AppLog.add('voice', 'idle ${_idleStopAfter.inSeconds}s — ending session');
      unawaited(_closeAfterQuiet());
    });
  }

  /// Something outside the conversation is still going: a card waiting on
  /// the owner's TAP (a confirmation, a contact pick, the camera), a phone
  /// call, or a call the assistant placed to a business or a contact. That
  /// last one can run for minutes, and its outcome comes back to this
  /// conversation — closed, the owner would never hear what they said.
  bool get _sessionWaiting =>
      pendingConfirmation != null ||
      ambiguousContacts.isNotEmpty ||
      _deviceFlowActive ||
      PhoneStateGuard.instance.inCall ||
      callStillRunning(_callStatus, _callStatusAt, DateTime.now());

  /// Closes cleanly with a short caption and no spoken goodbye.
  Future<void> _closeAfterQuiet() async {
    await endInlineConversation();
    if (_foreground) AppFeedback.toast('Conversation closed after one minute of inactivity.');
  }

  // ---------------- WHERE THE OWNER IS ----------------

  Timer? _locationTicker;

  /// Every 5 minutes while the app is on screen (owner, 2026-09-24: "my
  /// assistant should be aware of user location when he makes any
  /// requests"). Every turn carries the latest fix (the brain's
  /// deviceContext).
  void _startLocationTicker() {
    _locationTicker?.cancel();
    _locationTicker = Timer.periodic(
        const Duration(minutes: 5), (_) => unawaited(_refreshLocation()));
  }

  Future<void> _refreshLocation() async {
    try {
      await LocationService.instance.refresh();
    } catch (_) {}
  }

  /// A request that needs the owner's position, with location unknown.
  void _maybeAskLocationFor(String text) {
    if (ApiService.geoLat != null) return;
    if (!LocationService.needsHere(text)) return;
    unawaited(_maybeAskLocation());
  }

  bool _askingLocation = false;

  /// ASKED ONCE, EVER: a one-line explainer and Android's dialog, the
  /// first time a request needs the owner's location and cannot have it.
  /// LocationService remembers that it asked. The next turn carries the
  /// new permission and the fix, so the tools that need them are offered.
  Future<void> _maybeAskLocation() async {
    if (_askingLocation || ApiService.geoLat != null) return;
    _askingLocation = true;
    try {
      final wasOn = await LocationService.instance.granted();
      if (wasOn) return; // allowed, just no fix yet — nothing to ask
      final ok = await LocationService.instance
          .askOnce(explain: (line) => AppFeedback.toast(line));
      if (!ok) return;
      await _refreshLocation();
      AppFeedback.toast('Location access is enabled. Please repeat your request.');
    } catch (_) {
    } finally {
      _askingLocation = false;
    }
  }

  // ---------------- CALL HISTORY ----------------

  static const _kCallLogExplained = 'call_log_explained';

  void _setLocalError(String message) {
    _stuckWatchdog?.cancel();
    _stuckWatchdog = null;
    errorMessage = message;
    phase = AssistantPhase.error;
    notifyListeners();
  }

  void _haptic(AssistantPhase p) {
    switch (p) {
      case AssistantPhase.waitingForConfirmation:
      case AssistantPhase.inCall:
        HapticFeedback.mediumImpact();
      case AssistantPhase.completed:
        HapticFeedback.lightImpact();
      case AssistantPhase.error:
        HapticFeedback.heavyImpact();
      default:
        break;
    }
  }
}

/// One caption line: who is talking and the text so far this turn.
class CaptionLine {
  final String speaker; // 'you' | 'hari'
  final String text;
  const CaptionLine(this.speaker, this.text);
}

/// The shortcut runner's hands in the app: each step goes through the
/// engine's own device-action switch; a step that has to wait for the
/// owner gets a notification (Android lets an app open another only while
/// it is on screen).
class _EngineShortcutPorts implements ShortcutPorts {
  _EngineShortcutPorts(this.engine);
  final AssistantEngine engine;

  @override
  Future<void> perform(Map<String, dynamic> action) async =>
      unawaited(engine.performDeviceAction(action));

  @override
  // Android only lets an app open another app while it is in front; the
  // runner keeps the rest for the owner's return.
  Future<bool> canLaunchFromBackground() async => false;

  @override
  Future<void> notifyContinue(ShortcutRunDirective d, ShortcutEnvelope next) =>
      ReminderNotifications.instance
          .showNow(d.name, 'Tap to continue: ${next.label}');

  @override
  Future<void> notifyUnfinished(String name, String label) =>
      ReminderNotifications.instance.showNow(name, "Not completed: $label");

  @override
  Future<void> wait(Duration d) => Future<void>.delayed(d);
}

/// The answer owed to the brain for one device action: given once. A
/// failure reported while it runs turns a plain "done" into that failure.
class _DeviceReply {
  _DeviceReply(this._respond);

  final void Function(DeviceOutcome outcome) _respond;
  bool answered = false;
  String? failed;

  void answer(DeviceOutcome outcome) {
    if (answered) return;
    answered = true;
    final why = failed;
    _respond(outcome.ok && why != null ? DeviceOutcome.failed(why) : outcome);
  }
}

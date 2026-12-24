part of 'assistant_engine.dart';

/// The phone itself: camera, documents, links, screens and controls.
extension EngineDevice on AssistantEngine {
  /// "WHAT IS THIS?" — the camera, then ONE brain turn with the photo and
  /// the owner's question, answered by the cloud model. The turn that asked for the camera
  /// has already answered; this is the next one. The microphone is held
  /// shut for the whole capture — the shutter, and whatever the owner
  /// mutters while framing the shot, are not a question.
  Future<void> _analyzeCamera(String question) async {
    XFile? shot;
    try {
      shot = await holdMicDuring(() => AssistantEngine._pick(ImageSource.camera));
    } catch (e) {
      AppLog.add('vision', 'camera failed: $e');
      _reportDeviceFailure('analyze_camera',
          reason: 'the camera would not open');
      await _tellModel('[SYSTEM] ERROR: the camera could not be opened, so no '
          'photo was taken. Say so plainly in one sentence.');
      return;
    }
    if (shot == null) {
      await _tellModel('[SYSTEM] The owner closed the camera without taking a '
          'photo; nothing was looked at. Acknowledge in a few words.');
      return;
    }
    await _askWithPicture(shot, question);
  }

  /// LOOK AT A PICTURE THEY ALREADY HAVE (look_at_screenshot) and answer
  /// about it, as a turn with the picture. When it shows an upcoming event
  /// (an invite, a ticket, a booking), the model may put it on screen as
  /// one tap — a reminder or the phone's calendar — through an app-local
  /// tool offered only for this picture's turn.
  Future<void> _askAboutImage({
    required String question,
    String source = 'gallery',
  }) async {
    XFile? shot;
    try {
      shot = await holdMicDuring(() => AssistantEngine._pick(
            source == 'camera' ? ImageSource.camera : ImageSource.gallery,
            quality: 85,
          ));
    } catch (e) {
      AppLog.add('vision', 'picker failed: $e');
      _reportDeviceFailure('look_at_screenshot',
          reason: 'the picker would not open');
      await _tellModel(
          '[SYSTEM] ERROR: the gallery would not open, so NO image was '
          'read. Say so plainly.');
      return;
    }
    if (shot == null) {
      await _tellModel(
          '[SYSTEM] The user closed the picker without choosing an image. '
          'Nothing was read. Acknowledge briefly and move on.');
      return;
    }
    await _askWithPicture(shot, question, offerEventCard: true);
  }

  /// The picture and the question as a turn of their own, once the turn
  /// that asked for it is over.
  Future<void> _askWithPicture(XFile shot, String question,
      {bool offerEventCard = false}) async {
    Uint8List bytes;
    try {
      bytes = await shot.readAsBytes();
    } catch (e) {
      AppLog.add('vision', 'photo unreadable: $e');
      await _tellModel(
          '[SYSTEM] ERROR: the photo could not be read on the phone, so '
          'nothing was looked at. Say so and offer to try again.');
      return;
    }
    final mime =
        shot.path.toLowerCase().endsWith('.png') ? 'image/png' : 'image/jpeg';
    final image = AiAttachment(
        kind: 'image', mimeType: mime, bytes: bytes, path: shot.path);
    final ask =
        question.trim().isEmpty ? 'What is in this picture?' : question.trim();
    // After the turn that opened the camera, never instead of it.
    while (_turnRunning) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    final remove =
        offerEventCard ? brain.localTools.register(_eventCardTool) : null;
    try {
      await _runTurn(ask,
          mode: BrainMode.voice, image: image, fromOwner: false);
    } finally {
      remove?.call();
    }
  }

  /// Voice-driven document capture: open the camera or gallery, then file
  /// the shot into document memory with the owner's own words as the note
  /// (so "the receipt I saved after the doctor" is findable later).
  ///
  /// [person] is who the document BELONGS to ("save this scan for
  /// Prasant") — it lands in that person's records.
  Future<void> _captureDocument(String note,
      {int? clientId, String? person, String source = 'camera'}) async {
    XFile? shot;
    try {
      shot = await holdMicDuring(() => AssistantEngine._pick(
            source == 'gallery' ? ImageSource.gallery : ImageSource.camera,
          ));
    } catch (_) {
      await _tellModel(
          'Say this to me now, in my language: "I couldn\'t open the camera."');
      return;
    }
    if (shot == null) {
      await _tellModel(
          'Say this to me now, in my language: "Okay, nothing saved."');
      return;
    }
    try {
      final bytes = await shot.readAsBytes();
      final result = await ApiService.uploadDocumentDetailed(
        bytes: bytes,
        filename: 'Capture.jpg',
        mimeType: 'image/jpeg',
        note: note,
        clientId: clientId,
        person: person,
      );
      documentCards = [result.document];
      _changed();

      // Report WHERE the server actually filed it — never where we hoped.
      final String toast;
      final String spoken;
      if (result.filedUnderClient) {
        toast = "Saved to ${result.clientName}'s file.";
        spoken = "Saved to ${result.clientName}'s file.";
      } else if (result.clientCandidates.length > 1) {
        final names = result.clientCandidates.join(' and ');
        toast = 'Saved to your documents. "$person" matched $names.';
        spoken = 'Saved to your documents for now — $names both match '
            '"$person". Tell me which one and I\'ll file it.';
      } else if (person != null && person.trim().isNotEmpty) {
        toast = 'Saved to your documents. No client named "$person" was found.';
        spoken = "I saved it to your documents, but I couldn't find a "
            "client or patient named $person. Add them from the Clients "
            "screen and I'll file it there.";
      } else {
        toast = 'Saved to your documents.';
        spoken = 'Saved to your documents. Ask me about it anytime.';
      }
      // Visible proof on WHATEVER screen the owner is on.
      AppFeedback.toast(toast, tone: FeedbackTone.success, spoken: true);
      // The assistant confirms the save itself AND knows to use
      // get_last_document for follow-ups ("what does it say?").
      await _tellModel(
          '[SYSTEM] I just scanned a document. Server result: "$spoken" '
          'It is being analyzed right now. If I ask to save/put/file '
          '"this" under a client or patient, call file_document_under_client '
          '(do not open the camera). When I ask about "the image/photo/'
          'document I just scanned" or what it says, call get_last_document '
          'and answer from its text. Now tell me the server result above '
          'in one short sentence, in my language.');
    } on DocumentUploadException catch (e) {
      final why = e.message.isNotEmpty
          ? e.message
          : 'the server refused the upload (${e.statusCode})';
      AppFeedback.toast("Unable to save the scan: $why.", spoken: true);
      await _tellModel(
          '[SYSTEM] ERROR: the scan was NOT saved — $why. Say that '
          'plainly in one sentence; nothing was saved.');
    } catch (_) {
      AppFeedback.toast("Unable to save the scan. Check your internet connection.",
          spoken: true);
      await _tellModel('[SYSTEM] ERROR: the scan could not be uploaded (no '
          'connection), so NOTHING was saved. Say so and suggest trying again.');
    }
  }

  Future<void> _handlePhoneControl(Map<String, dynamic> e) async {
    final dc = DeviceControlService.instance;
    final action = (e['action'] ?? '').toString();
    bool ok = false;
    String? report; // a [SYSTEM] line the model needs to answer with
    switch (action) {
      case 'flashlight_on':
        ok = await dc.torch(true);
      case 'flashlight_off':
        ok = await dc.torch(false);
      case 'volume_set':
        ok = await dc.volume('set', value: (e['value'] as num?)?.toInt() ?? 50);
      case 'volume_up':
        ok = await dc.volume('up');
      case 'volume_down':
        ok = await dc.volume('down');
      case 'mute':
        ok = await dc.volume('mute');
      case 'unmute':
        ok = await dc.volume('unmute');
      case 'media_play':
        ok = await dc.media('play');
      case 'media_pause':
        ok = await dc.media('pause');
      case 'media_next':
        ok = await dc.media('next');
      case 'media_previous':
        ok = await dc.media('previous');
      case 'battery':
        final pct = await dc.battery();
        ok = pct != null;
        report = pct != null
            ? '[SYSTEM] Battery is at $pct percent. Tell me in one short sentence.'
            : '[SYSTEM] ERROR: battery level could not be read.';
      case 'open_settings':
        ok = await dc.openPanel((e['panel'] ?? 'settings').toString());
      // THE RINGER AND DO NOT DISTURB (build 120, shortcuts). Android asks
      // the owner once, on its own page, before an app may silence the
      // phone: that page is opened (never flipped for him), and silent
      // falls back to vibrate meanwhile — said plainly, not claimed.
      case 'ringer_silent':
        final r = await dc.ringer('silent');
        if (r == 'needs_access') {
          // Vibrate first, so the phone is quiet while he decides.
          ok = await dc.ringer('vibrate') == 'ok';
          final opened = await _askDndAccess();
          report = ok
              ? '[SYSTEM] The phone is on VIBRATE, not silent: full silent needs Do Not '
                  'Disturb access${opened ? ' — it is the switch on the screen I opened' : ', which they can allow later'}. '
                  'Say that in one short line.'
              : null;
        } else {
          ok = r == 'ok';
        }
      case 'ringer_vibrate':
        ok = await dc.ringer('vibrate') == 'ok';
      case 'ringer_normal':
        ok = await dc.ringer('normal') == 'ok';
      case 'dnd_on':
      case 'dnd_off':
        final r = await dc.dnd(action == 'dnd_on');
        if (r == 'needs_access') {
          final opened = await _askDndAccess();
          ok = true; // nothing failed: it is waiting on his switch
          report =
              '[SYSTEM] Do Not Disturb was NOT changed: it needs Do Not Disturb '
              'access${opened ? ' — it is the switch on the screen I opened' : ', which they can allow later'}. '
              'Say that in one short line.';
        } else {
          ok = r == 'ok';
        }
      default:
        ok = false;
    }
    if (report == null && !ok) {
      report =
          '[SYSTEM] ERROR: the phone could not perform "$action" — tell me plainly.';
      AppFeedback.toast("Unable to perform that action on this phone.", spoken: true);
      _reportDeviceFailure('phone_control',
          target: action, reason: 'the phone refused or could not do it');
    }
    if (report != null) await _tellModel(report);
  }

  Future<bool> _askDndAccess() async {
    if (_dndAccessAsked) return false;
    _dndAccessAsked = true;
    final ctx = AvatarMessageService.navigatorKey.currentContext;
    if (ctx == null || !_foreground) return false;
    final open = await showAppDialog<bool>(
      context: ctx,
      builder: (c) => AlertDialog(
        title: const Text('Allow Full Silent Mode'),
        content: const Text(
            'To place your phone fully on silent, please allow "Do Not Disturb" '
            'access for MyAssistant once, then return. Until then, vibrate mode is used.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Use Vibrate')),
          FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Open Settings')),
        ],
      ),
    );
    if (open != true) return false;
    _leftForExternalApp = true;
    return DeviceControlService.instance.openDndAccess();
  }

  /// Shows one of our own documents through the SAME presenter the
  /// gallery and the generated-image card already use — so it opens in
  /// the app, with the session token attached, instead of in a browser
  /// that cannot authenticate.
  Future<void> _openOwnDocument(int id) async {
    try {
      final all = await ApiService.fetchDocuments();
      final doc = all.where((d) => d.id == id).firstOrNull;
      if (doc != null && (onShowDocuments?.call([doc]) ?? false)) return;
    } catch (_) {
      // fall through to the honest message
    }
    AppFeedback.toast('The document is saved. Open it from Hub, My Documents.');
  }

  Future<void> _openExternalUrl(String url) async {
    final docId = AssistantEngine._ourDocumentId(url);
    if (docId != null) {
      _leftForExternalApp = false; // staying in the app after all
      await _openOwnDocument(docId);
      return;
    }
    // AN INTENT URI IS NOT A WEB ADDRESS.
    //
    // Tools that reach the phone's own apps — the clock for alarms and
    // timers, the launcher for Home, an app's settings page — send
    // `intent://#Intent;action=…;end`, which has no host. This code used
    // to synthesise an https URL from that empty host and hand "https://"
    // to a browser: asking for an alarm at 5:50 opened Brave, and because
    // the tool had already reported success the assistant said the alarm
    // was set. It had not been.
    //
    // Intent URIs now go to the platform, which is what parses them. Only
    // a REAL fallback URL declared in the URI is ever opened as a page.
    // BOTH FORMS. The server used to emit `intent://#Intent;…` and now
    // emits `intent:#Intent;…` — the slashes made parseUri treat
    // everything before #Intent as a DATA uri, which no clock intent
    // filter matches. Testing that server change never exercised this
    // line, so the new URLs stopped matching here, skipped the native
    // launcher entirely and fell through to the web-link path, which
    // cannot open them. Matching the scheme rather than the slashes means
    // neither side can break the other again.
    if (url.startsWith('intent:')) {
      var launched = false;
      try {
        launched = await const MethodChannel('hari/intent')
                .invokeMethod<bool>('launch', {'uri': url}) ??
            false;
      } catch (e) {
        AppLog.add('intent', 'native launch failed: $e');
      }
      if (launched) return;

      final fb = RegExp(r'S\.browser_fallback_url=([^;]+);').firstMatch(url);
      if (fb != null) {
        // The URI itself named a web page to use instead — that one is
        // legitimate to open.
        await _openExternalUrl(Uri.decodeComponent(fb.group(1)!));
        return;
      }
      // Nothing on this phone can do it. Say so, and retract the record —
      // never open a browser as a consolation prize.
      final action =
          RegExp(r'action=([^;]+);').firstMatch(url)?.group(1) ?? 'that';
      AppFeedback.toast("No app on this phone can perform that action.",
          tone: FeedbackTone.error, spoken: true);
      // NOTHING OPENED, SO NOBODY LEFT. The flag is set optimistically
      // before the launch is attempted; left true on a dead end it made
      // the NEXT ordinary interruption — a notification, a permission
      // sheet, a one-second screen lock — end the conversation instead
      // of resuming it. open_any_app already clears it on failure.
      _leftForExternalApp = false;
      _reportDeviceFailure('open_url',
          target: action, reason: 'no app on the phone can handle it');
      await _tellModel(
          '[SYSTEM] ERROR: nothing on this phone could perform "$action", so '
          'it did NOT happen — no alarm, timer or screen was opened. Tell me '
          'plainly that it failed and do not claim it worked.');
      return;
    }

    // An ordinary web or app link.
    var ok = false;
    // The provider's app claims its own https links (app links) — this
    // opens Swiggy itself rather than a browser tab when installed.
    try {
      ok = await launchUrl(Uri.parse(url),
          mode: LaunchMode.externalNonBrowserApplication);
    } catch (_) {}
    if (!ok) {
      try {
        ok = await launchUrl(Uri.parse(url),
            mode: LaunchMode.externalApplication);
      } catch (_) {}
    }
    if (!ok) {
      AppFeedback.toast(
          'Unable to open the app for that request. Nothing was ordered or booked.',
          spoken: true);
      _leftForExternalApp = false; // the app never went anywhere
      // The server recorded this as done the moment it dispatched it. Tell
      // it the truth so the log stops claiming a success, and so the next
      // turn cannot say it opened.
      _reportDeviceFailure('open_url',
          target: url, reason: 'nothing could open that link');
      await _tellModel(
          '[SYSTEM] ERROR: The phone could not open the app for that action, '
          'so NOTHING was ordered, booked or opened. Tell me plainly that it '
          'failed.');
    }
  }

  /// The app's own screens that a voice command may open. Returning null
  /// for anything unknown is deliberate: the tool already validates its
  /// enum, and a screen that cannot be built must be reported as a
  /// failure rather than silently doing nothing.
  WidgetBuilder? _appScreenBuilder(String screen,
          [Map<String, dynamic> e = const {}]) =>
      switch (screen) {
        // "Record this meeting" — straight into recording.
        'meeting_recorder' => (_) => MeetingRecorderScreen(
              autoStart: true,
              title: (e['title'] ?? '').toString(),
              participants: (e['participants'] ?? '').toString(),
            ),
        'reminders' => (_) => const RemindersScreen(),
        'call_notes' => (_) => const CallNotesScreen(),
        'documents' => (_) => const DocumentsScreen(),
        'clients' => (_) => const ClientsScreen(),
        'stocks' => (_) => const StocksScreen(),
        'diagnostics' => (_) => const DiagnosticsScreen(),
        'mcp' => (_) => const McpServersScreen(),
        'news' => (_) => const NewsScreen(),
        // "Open my calendar": this app's own calendar, never Google's
        // (owner, 2026-09-30: it said Google Calendar was not connected).
        'calendar' => (_) => const CalendarScreen(),
        'focus' => (_) => const FocusScreen(),
        // "Send a video note to …" with no video recorded yet: the server
        // opens the place to record it (send_video_note, 2026-09-26).
        'avatar_identity' => (_) => const AvatarIdentityScreen(),
        // "Open my connected apps" (build 120).
        'connected_apps' => (_) => const ConnectedAppsScreen(),
        // "Show my shortcuts" (build 120).
        'shortcuts' => (_) => const ShortcutsScreen(),
        // "Show my shopping list" (shopping_list_show, build 124), or one
        // kind of it ("my grocery list").
        'shopping_list' => (_) => ShoppingListScreen(
              category: (e['category'] as String?)?.trim().isEmpty ?? true
                  ? null
                  : (e['category'] as String).trim(),
            ),
        // "Open my kundli" (jyotish, 2026-11-22): the Vedic horoscope.
        'jyotish' => (_) => const JyotishScreen(),
        _ => null,
      };

  /// shop_handoff: the first thing opens (in its app when it is installed,
  /// else the browser) and the notification offers the rest. The answer
  /// is what really happened — where it opened, or that nothing did.
  Future<void> _shopFromList(Map<String, dynamic> e) async {
    final h = ShopHandoff.fromJson(e);
    if (h == null) {
      _reportDeviceFailure('shop_from_list',
          reason: 'there was nothing to open');
      await _tellModel(
          '[SYSTEM] ERROR: nothing from the shopping list could be opened on the '
          'phone, so NOTHING was opened, ordered or paid. Say so plainly in one sentence.');
      return;
    }
    // We are sending them to the shopping app on purpose (see open_url).
    _leftForExternalApp = true;
    final r = await ShopHandoffRunner.instance.start(h);
    final s = r.step;
    if (!r.opened || s == null) {
      _leftForExternalApp = false;
      _reportDeviceFailure('shop_from_list',
          reason: s == null
              ? 'no safe link to open'
              : 'nothing could open ${s.item.name}');
      await _tellModel('[SYSTEM] ERROR: the phone could not open '
          '${s == null ? 'any of those links safely' : s.item.name}, so NOTHING was opened, '
          'ordered or paid. Say so plainly in one sentence.');
      return;
    }
    // Inside the action it is its answer; outside one it needs no turn.
    if (Zone.current[AssistantEngine._deviceReplyKey] is! _DeviceReply) return;
    final where = r.inApp ? s.label : 'the browser';
    final more = r.total > 1
        ? ' The notification on the phone offers the next of the ${r.total} things.'
        : '';
    await _tellModel(
        '[SYSTEM] Opened ${s.item.name} in $where.$more Nothing is ordered or '
        'paid: they choose and pay in the app themselves.');
  }

  /// "OPEN VOICE SETTINGS" (2026-10-06). The conversation ends once her
  /// "Opening voice settings." has played — a session's voice is fixed, so
  /// the new one can only start fresh — then the picker opens, where every
  /// voice's sample can be heard. The pick is saved (VoiceChoice), and the
  /// fast voice is warmed in it, so the next tap is answered in that voice.
  Future<void> _openVoiceSettings() async {
    AppLog.add('voice', 'voice settings asked for: ending the conversation');
    _endAfterTurn = true;
    if (_listening) unawaited(_stopListening());
    if (!_turnRunning) unawaited(_endWhenQuiet());
    final until = DateTime.now().add(const Duration(seconds: 12));
    while ((_voiceOn || inlineVoice) && DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    if (_voiceOn || inlineVoice) await leaveConversation();
    final nav = AvatarMessageService.navigatorKey.currentState;
    if (nav == null) {
      AppLog.add('voice', 'voice settings: no screen to open them on');
      return;
    }
    await LiveVoicePrefs.load();
    final live = (await AiConfigStore.instance.get()).live;
    final current = LiveVoicePrefs.voiceFor(live);
    final picked = await nav.push<String>(
      MaterialPageRoute(builder: (_) => VoicePickerScreen(selectedId: current)),
    );
    if (picked == null || picked.toLowerCase() == current.toLowerCase()) return;
    final why = await VoiceChoice.save(picked);
    if (why != null) {
      AppFeedback.toast(why);
      return;
    }
    final name = '${picked[0].toUpperCase()}${picked.substring(1)}';
    AppLog.add('voice', 'voice changed to $picked');
    AppFeedback.toast('Voice set to $name. Tap the orb to hear it.');
    // Connected now in the new voice (warm() replaces the old session).
    if (_liveWanted && _foreground) {
      unawaited(_live.warm().catchError((Object _) => false));
    }
  }

  /// A TASK INSIDE ANOTHER APP (owner, 2026-11-01): open the app, let the
  /// screen agent work through it (services/screen_agent.dart), and tell
  /// the conversation how it ended. Screen control off: its setting opens
  /// and she says how to switch it on; nothing is done.
  Future<void> _runScreenTask(String app, String goal) async {
    // Not in the Google Play version (owner, 2026-11-28): the screen agent
    // is left out of that build, so nothing offers to switch it on.
    if (kPlayStoreBuild) {
      await _tellModel('[SYSTEM] Working inside other apps is not available in '
          'this version of the app. Say so plainly and offer to open the app instead.');
      return;
    }
    const agent = ScreenAgent();
    bool on;
    try {
      on = await agent.enabled();
    } catch (_) {
      on = false;
    }
    if (!on) {
      AppFeedback.toast('Enable "MyAssistant Screen Control" so that your assistant can work in other apps.');
      try {
        await agent.openSettings();
      } catch (_) {}
      await _tellModel('[SYSTEM] Screen control is OFF, so nothing was done in $app. Accessibility '
          'settings are open now: tell me in one short sentence to switch on "MyAssistant screen '
          'control" there and then ask again.');
      return;
    }
    _leftForExternalApp = true;
    String? opened;
    try {
      opened = await const MethodChannel('hari/intent').invokeMethod<String>(
          'launchApp', {'name': app, 'pkg': await QuickAppStore.instance.pkgFor(app) ?? ''});
    } catch (_) {}
    if (opened == null || opened.isEmpty) {
      _leftForExternalApp = false;
      await _tellModel('[SYSTEM] "$app" could not be opened (it may not be installed), so '
          'nothing was done. Say so in one short sentence.');
      return;
    }
    // The app's first screen, before the first look at it.
    await Future<void>.delayed(const Duration(milliseconds: 1800));
    AppLog.add('screen', 'task in $app: $goal');
    final r = await ScreenTaskRunner().run(goal, app: app);
    AppLog.add('screen', 'task ${r.ok ? 'done' : 'ended'} after ${r.steps} steps: ${r.summary}');
    AppFeedback.toast(r.summary);
    await _tellModel('[SYSTEM] The task in $app ${r.ok ? 'is finished' : 'did not finish'}: '
        '${r.summary} Tell me that in one short sentence, in my language.'
        '${r.ok ? '' : ' Do not say it was done.'}');
  }

  /// "Scan this visiting card" — the camera, the server's reading, and the
  /// result sheet (add to contacts / say hello / call). The microphone is
  /// held shut meanwhile, as for any camera flow.
  Future<void> _scanBusinessCard() async {
    await holdMicDuring(() async {
      final ctx = AvatarMessageService.navigatorKey.currentContext;
      if (ctx == null || !ctx.mounted) {
        _reportDeviceFailure('scan_business_card',
            reason: 'no screen to show the camera on');
        await _tellModel('[SYSTEM] ERROR: the card scanner could not open on '
            'this screen, so nothing was saved. Say so in ONE short sentence.');
        return;
      }
      final person = await BusinessCardFlow.scan(ctx);
      if (person == null) {
        _reportDeviceFailure('scan_business_card',
            reason: 'cancelled or unreadable');
        await _tellModel('[SYSTEM] The card scan was cancelled or could not be '
            'read, so nothing was saved. Say so in ONE short sentence.');
      } else {
        final company = (person['company'] ?? '').toString();
        await _tellModel('[SYSTEM] Saved ${person['name']}'
            '${company.isEmpty ? '' : ' of $company'} from the business card. '
            'Buttons to add them to phone contacts and say hello on WhatsApp '
            'are on screen. Confirm in ONE short sentence.');
      }
    });
  }
}

part of 'assistant_engine.dart';

/// Calling people: finding the number, dialling, and following a call the
/// assistant places.
extension EngineCalls on AssistantEngine {
  /// Live-mode "call X [and tell them Y]": resolve the name against the
  /// phone's contacts and act. The spoken yes already happened inside the
  /// live conversation — since 2026-09-26 a relayed message is read back
  /// word for word and confirmed before the server sends this — so a
  /// single match proceeds immediately, no second tap to approve.
  Future<void> _handleResolveAndCall(String name, String? message,
      {bool agentAvailable = false,
      String via = 'phone',
      int retryTimes = 0,
      int retryGapMinutes = 0,
      String? tone,
      String? language,
      String? voice}) async {
    if (name.trim().isEmpty) return;
    // THE ANSWER TO "WHICH ONE?" (2026-11-21): with several matches on the
    // table, "2", "the second one" or "ending 8765" picks that contact.
    if (ambiguousContacts.isNotEmpty) {
      final i = pickNumberedContact(name, ambiguousContacts);
      if (i != null) {
        if (message != null && message.trim().isNotEmpty) _localCallTask = message;
        await _actOnResolvedCall(ambiguousContacts[i]);
        return;
      }
    }
    // Whatever the user decided about a no-answer. Zero means one
    // attempt — the assistant never invents a retry.
    _localCallRetryTimes = retryTimes;
    _localCallRetryGap = retryGapMinutes;
    _localCallTone = tone;
    _localCallVoice = voice;
    _localCallLanguage = language;
    _localCallTask = message;
    _localCallAgentAvailable = agentAvailable;
    _localCallVia = via;

    // EMERGENCY ("call an ambulance", "call 112"): skip contacts AND the
    // relay — the handset dials the short code itself, immediately.
    final sos = CallService.emergencyNumber(name);
    if (sos != null) {
      _localCallTask = null; // no message ever rides an emergency call
      await _actOnResolvedCall(
          ContactMatch(id: '', name: '${name.trim()} ($sos)', phone: sos));
      return;
    }

    // The user SPOKE a number ("call 6360139965") — the model passes it as
    // the name. Searching contacts for a digit string always fails; dial
    // it directly instead.
    final digits = name.replaceAll(RegExp(r'[^\d+]'), '');
    if (digits.replaceAll('+', '').length >= 7 &&
        digits.length >= name.trim().length - 4) {
      await _actOnResolvedCall(
          ContactMatch(id: '', name: name.trim(), phone: digits));
      return;
    }

    // No contacts permission = no lookup = no call. Say EXACTLY that —
    // the worst outcome is the assistant claiming a call it never made.
    if (!await CallService.instance.ensurePermission()) {
      AppFeedback.toast(
          'Contacts access is disabled, so the call to "$name" was not placed. '
          'Enable Contacts in Settings.',
          tone: FeedbackTone.error,
          spoken: true);
      await _tellModel(
          '[SYSTEM] ERROR: Contacts permission is turned off on this '
          'phone, so "$name" could not be looked up and NO call was '
          'placed. Tell me plainly that the call failed because contacts '
          'access is off, and that I should enable the Contacts '
          'permission in the phone settings. Do NOT say the call was '
          'made.');
      return;
    }

    List<ContactMatch> matches = const [];
    try {
      final found = await CallService.instance.findContacts(name);
      matches = [
        for (final c in found)
          if (CallService.instance.bestNumber(c).isNotEmpty)
            ContactMatch(
              id: c.id,
              name: c.displayName,
              phone: CallService.instance.bestNumber(c),
            ),
      ];
    } catch (_) {}

    // Device contacts had nothing — ask the SERVER, which knows the synced
    // address book, the client files, AND registered app users. This is
    // what lets "call Dhanush" work when he's saved under a nickname (or
    // only exists as an app user the caller knows by real name).
    if (matches.isEmpty) {
      try {
        final r = await ApiService.getJson(
            '/contacts/resolve?name=${Uri.encodeComponent(name.trim())}');
        final m = r?['match'];
        if (m is Map && (m['phone'] as String? ?? '').isNotEmpty) {
          matches = [
            ContactMatch(
              id: '',
              name: m['name'] as String? ?? name,
              phone: m['phone'] as String,
            ),
          ];
        } else {
          final cands = (r?['candidates'] as List?) ?? const [];
          matches = [
            for (final c in cands.whereType<Map>())
              if ((c['phone'] as String? ?? '').isNotEmpty)
                ContactMatch(
                  id: '',
                  name: c['name'] as String? ?? name,
                  phone: c['phone'] as String,
                ),
          ];
        }
      } catch (_) {}
    }

    if (matches.isEmpty) {
      // Tell whichever brain is running, so the assistant says it instead
      // of the user waiting on a call that can never come.
      AppFeedback.toast('No contact named "$name" was found. No call was placed.',
          spoken: true);
      await _tellModel(
          '[SYSTEM] ERROR: No contact named "$name" was found on the '
          'phone, so NO call was placed. Tell me that plainly — do NOT '
          'say the call was made.');
      return;
    }

    // HEARD WRONG, SAVED RIGHT (2026-10-11): "jayatha mawa" for the
    // contact "Jayantha Mava". One contact that only SOUNDS like the name
    // is a good guess, not an instruction: ask "did you mean…?" once,
    // instead of "I couldn't find anyone" or dialling a guess.
    if (matches.length == 1 &&
        matches.first.id.isNotEmpty &&
        CallService.instance.onlySoundsLike(matches.first.name, name)) {
      _localCallFlow = true;
      ambiguousContacts = [matches.first];
      _pendingLookupName = name;
      _changed();
      _offerContactPicker();
      await _tellModel(
          '[SYSTEM] No contact is saved exactly as "$name"; the closest is '
          '"${matches.first.name}" (it sounds the same). NO call was placed. Ask '
          'in ONE short question: "Did you mean ${matches.first.name}?". If they '
          'say yes, call place_phone_call again with the name '
          '"${matches.first.name}", the same message, and confirmed:true — do '
          'not read the message back again.');
      return;
    }

    if (matches.length == 1) {
      await _actOnResolvedCall(matches.first);
      return;
    }

    // THE SAME PERSON SAVED THREE TIMES ("Ravi 1", "Ravi 2", "Ravi 3").
    //
    // Saying the FULL saved name is an instruction, not a guess: if
    // exactly one contact carries that name outright, dial it. Only a
    // bare "call Ravi" — which matches all three equally — is ambiguous.
    final spoken = CallService.instance.normalizedName(name);
    final exact = [
      for (final m in matches)
        if (CallService.instance.normalizedName(m.name) == spoken) m,
    ];
    if (exact.length == 1) {
      await _actOnResolvedCall(exact.first);
      return;
    }

    // Genuinely ambiguous. The agent ASKS — by voice, naming the options
    // exactly as they are saved so the answer ("Ravi 2") resolves to one
    // contact on the next turn. The picker still appears for a tap.
    _localCallFlow = true; // chooseContact routes back here
    ambiguousContacts = matches.take(6).toList();
    _pendingLookupName = name;
    _changed();
    _offerContactPicker();

    // NUMBERED (owner, 2026-11-21): the same name saved twice cannot be
    // told apart by name, so each option is read with its number and the
    // last digits of its phone number, and the user answers by number.
    await _tellModel(
        '[SYSTEM] "$name" matches ${ambiguousContacts.length} saved '
        'contacts: ${numberedContacts(ambiguousContacts)}. NO call was placed. '
        'Read the options to the user exactly like that, numbered, and ask '
        'which number to call, in ONE short question. When they answer, call '
        'place_phone_call again with name set to the NUMBER they chose (for '
        'example "2"), or the last digits they said.');
  }

  /// Acts on a resolved contact: agent relay (Hari speaks the message on
  /// the call herself) when a task + the server-side caller are available,
  /// else a plain direct dial for the user to talk.
  Future<void> _actOnResolvedCall(ContactMatch contact) async {
    HapticFeedback.mediumImpact();
    // The pick is made (by tap or by saying the full name): close the
    // picker flow. Left set, the NEXT confirmation card (an email, say)
    // was routed into the call branch of confirm() and its Yes was lost.
    _localCallFlow = false;
    if (ambiguousContacts.isNotEmpty) {
      ambiguousContacts = const [];
      _changed();
    }
    final task = _localCallTask;
    _localCallTask = null;

    // A WhatsApp call is placed BY THE PHONE, so the relay service (which
    // only dials normal numbers) is skipped entirely — _dialAndReport
    // below routes it to WhatsApp.
    final whatsapp = _localCallVia.startsWith('whatsapp');

    if (!whatsapp &&
        task != null &&
        task.isNotEmpty &&
        _localCallAgentAvailable) {
      String? id;
      String why = '';
      try {
        id = await ApiService.startAgentCall(
          toNumber: contact.phone,
          contactName: contact.name,
          task: task,
          retryTimes: _localCallRetryTimes,
          retryGapMinutes: _localCallRetryGap,
          tone: _localCallTone,
          voice: _localCallVoice,
          lang: _localCallLanguage,
        );
      } on TimeoutException {
        // SLOW IS NOT FAILED (2026-10-11): the server may still place it.
        // "Try again" here would ring them twice.
        await _tellModel('[SYSTEM] The calling service is slow to answer, so '
            'the call to ${contact.name} may still go out in a moment. Say that '
            'in one short sentence. Do NOT say it failed and do NOT call again '
            'unless I ask; the result will be in the Calls screen.');
        return;
      } catch (e) {
        id = null; // unavailable / quota / refused / offline
        why = e is AgentCallFailed && (e.say ?? '').trim().isNotEmpty
            ? e.say!.trim()
            : e is AgentCallUnavailable
                ? 'the calling service is not available right now'
                : e is QuotaExceeded
                    ? "today's limit for assistant calls is used up"
                    : 'the phone could not reach the server';
      }
      if (id != null) {
        // The call is the assistant's now: followed to its real end, and
        // its outcome said then, as a turn of its own.
        unawaited(_followAgentCall(id, contact.name));
        await _tellModel('[SYSTEM] The assistant is now calling '
            '${contact.name} to deliver the message; the result comes when '
            'the call ends. Say that in one short sentence.');
        return;
      }
      // A MESSAGE CALL IS THE ASSISTANT'S CALL, NEVER THE PHONE'S
      // (2026-09-26). This used to fall through to a direct dial. The
      // owner asked it to call 6360139965 — his own number — with a
      // message; the server was slow to answer, the phone gave up after
      // 20 s and dialled the number from the handset, and the relayed
      // call then met a busy line. "Use agent call … when such request is
      // made." So nothing is dialled here: the user hears that the call
      // could not be placed and decides.
      // WHY, AND THE WAY ON (2026-10-11): "nothing was dialled — try
      // again?" five times in a row helped nobody. The reason, then two
      // real choices.
      await _tellModel(
          '[SYSTEM] ERROR: The assistant could not place the call to '
          '${contact.name} with the message ($why), so nothing was dialled. '
          'Tell me that in one short sentence with the reason, then offer the '
          'two ways on: dial ${contact.name} from my phone now so I can say it '
          'myself, or send the message as a text (send_agent_message). Do NOT '
          'dial or send anything until I choose.');
      return;
    }

    await _dialAndReport(contact);
  }

  /// Places the call and reports what ACTUALLY happened.
  ///
  /// The dialer returning true only means the intent was accepted, so the
  /// phone's own call state is the witness: a call that really starts
  /// within a few seconds is `connected`, otherwise `unconfirmed`. The
  /// result goes to the server (admin "Task outcomes") and to the model,
  /// so the assistant never claims a call it cannot prove.
  Future<void> _dialAndReport(ContactMatch contact) async {
    final who = contact.name.isEmpty ? 'them' : contact.name;

    // WHATSAPP WAS ASKED FOR BY NAME. It rings differently and costs the
    // other person data, so a normal call is never a silent substitute:
    // if WhatsApp can't place it, we say so and offer, never assume.
    if (_localCallVia.startsWith('whatsapp')) {
      final video = _localCallVia == 'whatsapp_video';
      _localCallVia = 'phone';
      final fail =
          await CallService.instance.whatsappCall(contact.phone, video: video);
      if (fail == null) {
        AppFeedback.toast('WhatsApp ${video ? 'video ' : ''}call to $who…',
            tone: FeedbackTone.progress);
        await _reportCallResult(who, 'connected');
        await _tellModel('[SYSTEM] WhatsApp is placing the '
            '${video ? 'video ' : ''}call to $who now.');
        return;
      }
      final why = CallService.whatsappFailure(fail, who);
      AppFeedback.toast(why, tone: FeedbackTone.error, spoken: true);
      await _reportCallResult(who, 'failed', reason: fail);
      await _tellModel('[SYSTEM] ERROR: $why Tell me that plainly and ask '
          'whether I want a normal phone call instead — do NOT place one '
          'on your own.');
      return;
    }

    // ANY OTHER APP THEY NAMED — Telegram, Signal, Viber, whatever is on
    // the phone. Same contract as WhatsApp above: an app was asked for by
    // name, so a normal call is never a silent substitute. The apps are
    // DISCOVERED from the contact rather than hardcoded, so this works for
    // anything installed (his ask, 2026-09-20).
    if (_localCallVia != 'phone' && _localCallVia.isNotEmpty) {
      final raw = _localCallVia;
      _localCallVia = 'phone';
      final video = raw.endsWith('_video');
      final app = video ? raw.substring(0, raw.length - 6) : raw;
      final res = await CallService.instance
          .callViaApp(contact.phone, app, video: video);
      if (res.reason == null) {
        final shown = res.app ?? app;
        AppFeedback.toast('$shown ${video ? 'video ' : ''}call to $who…',
            tone: FeedbackTone.progress);
        await _reportCallResult(who, 'connected');
        await _tellModel('[SYSTEM] $shown is placing the '
            '${video ? 'video ' : ''}call to $who now.');
        return;
      }
      final why = CallService.appCallFailure(res.reason!, who, app,
          available: res.available);
      AppFeedback.toast(why, tone: FeedbackTone.error, spoken: true);
      await _reportCallResult(who, 'failed', reason: res.reason ?? 'failed');
      await _tellModel('[SYSTEM] ERROR: $why Tell me that plainly and ask '
          'whether I want a normal phone call instead — do NOT place one '
          'on your own.');
      return;
    }

    bool ok = false;
    try {
      ok = await CallService.instance.call(contact.phone);
    } catch (_) {
      ok = false;
    }
    if (!ok) {
      AppFeedback.toast('The phone could not start the call to $who.',
          tone: FeedbackTone.error, spoken: true);
      await _reportCallResult(who, 'failed',
          reason: 'the phone could not start the call');
      await _tellModel(
          '[SYSTEM] ERROR: The phone could NOT start the call to $who — '
          'no call is happening. Tell me plainly.');
      return;
    }

    // Watch the phone's real call state briefly (the guard is already
    // running for TTS muting) before deciding what to report.
    var connected = false;
    for (var i = 0; i < 12; i++) {
      if (PhoneStateGuard.instance.inCall) {
        connected = true;
        break;
      }
      await Future.delayed(const Duration(milliseconds: 500));
    }
    await _reportCallResult(who, connected ? 'connected' : 'unconfirmed',
        reason: connected ? '' : 'the phone never reported a call starting');
    await _tellModel(connected
        ? '[SYSTEM] The call to $who started on the phone.'
        : '[SYSTEM] The dialer opened for $who but the phone never '
            'confirmed a call started — do NOT claim the call happened.');
  }

  /// Pops the duplicate-name picker and acts on the tap immediately.
  void _offerContactPicker() {
    final list = ambiguousContacts;
    if (list.isEmpty) return;
    final show = onPickContact;
    if (show == null) return;
    show(_pendingLookupName, List.of(list), (chosen) {
      ambiguousContacts = const [];
      _changed();
      if (chosen == null) {
        // Dismissed: nothing is dialled, and the flow is closed out so the
        // assistant doesn't sit waiting on a choice that never comes.
        _localCallFlow = false;
        cancelAction();
        return;
      }
      chooseContact(chosen);
    });
  }

  /// Follows a server-placed relay call to its real end, keeping the
  /// call-status card honest and speaking the true outcome — never "done"
  /// unless the call actually landed.
  Future<void> _followAgentCall(String id, String who) async {
    callStatus = CallStatusInfo(status: 'dialing', contactName: who);
    _changed();
    String state = 'dialing';
    String? result;
    // A real conversation runs well past 3 minutes: the old deadline
    // announced "did not go through" while the call was still going.
    final deadline = DateTime.now().add(const Duration(minutes: 15));
    var unknown = 0;
    while (DateTime.now().isBefore(deadline)) {
      await Future.delayed(const Duration(seconds: 3));
      try {
        final st = await ApiService.agentCallStatus(id);
        state = st.state;
        result = st.result ?? result;
        unknown = 0;
      } catch (e) {
        // The server no longer knows this call (2026-10-11): say so after
        // a few tries instead of "still going on" fifteen minutes later.
        if (e.toString().contains('404') && ++unknown >= 5) {
          callStatus = null;
          _changed();
          await _tellModel('[SYSTEM] I lost track of the call to $who. Tell me '
              'in one short sentence to check the Calls screen for how it went. '
              'Do NOT say it went through and do NOT say it failed.');
          return;
        }
        continue; // transient poll failure — keep following
      }
      if (state == 'completed' || state == 'no_answer' || state == 'failed') {
        break;
      }
      callStatus = CallStatusInfo(status: state, contactName: who);
      _changed();
    }
    callStatus = null;
    _changed();
    final ended =
        state == 'completed' || state == 'no_answer' || state == 'failed';
    if (!ended) {
      // Still going (or we lost track of it): never claim it failed.
      await _tellModel(
          '[SYSTEM] The call to $who is still going on. Tell me in one short, '
          'warm sentence that the call is taking a while and its summary '
          'will be in the Calls screen once it ends.');
      return;
    }
    final said = result ??
        (state == 'completed'
            ? 'The call to $who is done.'
            : state == 'no_answer'
                ? '$who did not pick up, so the message was not delivered.'
                : 'The call to $who did not go through.');
    await _tellModel(
        '[SYSTEM] The call to $who has ended. Result: $said Tell me this '
        'now in one short sentence, exactly as it happened.'
        '${state == 'completed' ? '' : ' Then offer, in the same breath, to send the message as a text or to dial $who from my phone.'}');
  }

  /// The `call_log` device action: read the phone's call history and hand
  /// the assistant ONE line — counts, names, local times, at most five
  /// people. Call history is asked for here, the first time it is needed,
  /// with a one-line explainer; a refusal is told to the model plainly so
  /// it never guesses.
  Future<void> _answerCallLog(Map<String, dynamic> e) async {
    const filters = {'missed', 'all', 'incoming', 'outgoing'};
    final f = (e['filter'] ?? '').toString().toLowerCase().trim();
    final filter = filters.contains(f) ? f : 'all';
    final person = (e['person'] ?? '').toString().trim();
    final hours = ((e['since_hours'] as num?)?.round() ?? 24).clamp(1, 720);
    // How many the owner asked for ("my last 3 calls"); never more than
    // five people in the line.
    final limit = ((e['limit'] as num?)?.round() ?? 10).clamp(1, 50);
    if (!Platform.isAndroid) {
      await _tellModel('[SYSTEM] ERROR: this phone does not let apps read '
          'its call history, so NO calls were read. Say that plainly in one '
          'sentence — do not guess any calls.');
      return;
    }
    if (!await CallHistory.canRead()) {
      var explained = false;
      try {
        final p = await SharedPreferences.getInstance();
        explained = p.getBool(AssistantEngine._kCallLogExplained) ?? false;
        if (!explained) await p.setBool(AssistantEngine._kCallLogExplained, true);
      } catch (_) {}
      if (!explained) {
        AppFeedback.toast('Call history access is required to tell you who called.');
      }
      final r = await CallHistory.requestCallLog();
      AppLog.add('calls', 'call history permission: $r');
      if (r != 'granted') {
        _reportDeviceFailure('phone_calls',
            target: filter, reason: 'call history permission is off');
        final where = r == 'blocked'
            ? ' in the phone settings (App info, then Permissions)'
            : '';
        await _tellModel('[SYSTEM] ERROR: call history permission is off on '
            'this phone, so I could NOT read any calls. Tell me plainly in '
            'one sentence that I need to allow Call logs for the '
            'assistant$where. Do NOT guess or invent any calls.');
        return;
      }
      // Just allowed: the Missed calls card can fill in too.
      unawaited(MissedCallsService.instance.check(force: true));
    }
    final now = DateTime.now();
    List<CallEntry> calls;
    try {
      calls = await CallHistory.recent(
        filter: filter,
        person: person,
        since: now.subtract(Duration(hours: hours)),
        limit: 200,
      );
    } catch (err) {
      AppLog.add('calls', 'call history read failed: $err');
      _reportDeviceFailure('phone_calls',
          target: filter, reason: 'the call history could not be read');
      await _tellModel('[SYSTEM] ERROR: the call history could not be read '
          'just now, so NO calls were read. Say that plainly — do not guess '
          'any calls.');
      return;
    }
    // Missed calls the owner has now heard about are not greeted again.
    MissedCallsService.instance
        .markMentioned(calls.where((c) => c.type == 'missed'));
    await _tellModel(CallHistory.summaryLine(
      calls: calls,
      filter: filter,
      person: person,
      sinceHours: hours,
      now: now,
      maxPeople: limit,
    ));
  }
}

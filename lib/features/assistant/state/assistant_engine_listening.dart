part of 'assistant_engine.dart';

/// Hearing the owner: the live voice, the classic microphone, and falling
/// back from one to the other.
extension EngineListening on AssistantEngine {
  Future<void> _listenOnce(int epoch) async {
    _listening = true;
    partial = '';
    // THE BARGE-IN MICROPHONE LETS GO FIRST (voice audit, 2026-09-30): the
    // recogniser opening while it still held the microphone got nothing.
    try {
      await _bargeMade?.stop();
    } catch (_) {}
    if (epoch != _voiceEpoch || !_listening) return;
    // No listening ping (owner, 2026-10-04): the orb shows it is listening.
    if (phase != AssistantPhase.listening) {
      _setPhase(AssistantPhase.listening, silent: true);
    }
    var heard = '';
    HearError? failed;
    // A recogniser that never reports back must not hold "Listening" for
    // ever: past its own limit (30 s) it is let go, and listening starts
    // again (2026-09-30).
    var lastEvent = DateTime.now();
    var extended = false;
    void onDeadline() {
      if (epoch != _voiceEpoch || !_listening) return;
      // Still reporting (a long dictation, the cloud transcribing it): once
      // more, never for ever.
      if (!extended &&
          DateTime.now().difference(lastEvent) < const Duration(seconds: 15)) {
        extended = true;
        _listenGuard = Timer(AssistantEngine.listenDeadline, onDeadline);
        return;
      }
      AppLog.add('voice', 'the recogniser never finished: listening again');
      unawaited(_listenerMade?.cancel());
    }

    _listenGuard?.cancel();
    _listenGuard = Timer(AssistantEngine.listenDeadline, onDeadline);
    try {
      await for (final e in _listener.listen()) {
        if (epoch != _voiceEpoch || !_listening) break;
        lastEvent = DateTime.now();
        switch (e) {
          case HearPartial(:final text):
            partial = text;
            if (text.trim().isNotEmpty) {
              _lastLifeAt = DateTime.now();
              _captionLine('you', text);
            }
            _changed();
          case HearLevel(:final level):
            micLevel = level;
          case HearEndOfSpeech():
            micLevel = 0;
          case HearFinal(:final text, :final audio):
            heard = text.trim();
            if (audio != null) {
              _heardAudio = audio;
              _heardAt = DateTime.now();
            }
          case final HearError err:
            failed = err;
        }
      }
    } catch (_) {
      failed = const HearError('failed');
    } finally {
      _listenGuard?.cancel();
      _listenGuard = null;
    }
    if (epoch != _voiceEpoch) return; // the conversation ended meanwhile
    final wanted = _listening;
    _listening = false;
    micLevel = 0;
    partial = '';
    if (!wanted) return; // stopped on purpose: typing, a note, a camera
    final error = failed;
    if (error != null) return _hearFailed(error);
    _hearFailures = 0;
    if (heard.isEmpty) {
      // Nothing was said: listen again (the quiet minute ends it). A beat
      // first, so a recogniser that answers at once cannot spin.
      Future<void>.delayed(const Duration(milliseconds: 250), () {
        if (epoch == _voiceEpoch) _maybeListen();
      });
      return;
    }
    _lastLifeAt = DateTime.now();
    await _runTurn(heard, mode: BrainMode.voice);
  }

  /// Stops listening on purpose (what was heard so far is dropped).
  Future<void> _stopListening() async {
    if (!_listening) return;
    _listening = false;
    micLevel = 0;
    partial = '';
    if (_liveMode) {
      // The fast voice lets go of the microphone; its session stays.
      try {
        await _liveMade?.pause();
      } catch (_) {}
      return;
    }
    try {
      await _listenerMade?.cancel();
    } catch (_) {}
  }

  void _hearFailed(HearError e) {
    AppLog.add('voice', 'listening failed: ${e.code}');
    final epoch = _voiceEpoch;
    if (e.code == VoiceListener.sayAgain) {
      // The cloud could not write the words down; the phone's own
      // recogniser listens from now on (listen.dart). Asked once, aloud.
      AppLog.add('voice', 'the phone listens from now on');
      _lastLifeAt = DateTime.now(); // the conversation goes on
      _captionLine('assistant', AssistantEngine.sayAgainLine);
      unawaited(() async {
        await PhoneVoice.say?.call(AssistantEngine.sayAgainLine);
        if (epoch == _voiceEpoch) _maybeListen();
      }());
      return;
    }
    if (e.code == 'permission') {
      unawaited(_stopVoice());
      // Declined at sign-up ("Continue With Typing Only"): ask now, once
      // per tap, where the user can see why. Blocked for good: Settings.
      unawaited(() async {
        try {
          final st = await Permission.microphone.request();
          if (st.isGranted) {
            _setLocalError('Microphone allowed. Please tap again to talk.');
            return;
          }
          if (st.isPermanentlyDenied) {
            _setLocalError('Microphone access is blocked. Please allow it in Settings to talk to your assistant.');
            return;
          }
        } catch (_) {}
        _setLocalError('Microphone access is required to talk. You can still type your request.');
      }());
      return;
    }
    _hearFailures++;
    if (e.permanent || _hearFailures >= 3) {
      unawaited(_stopVoice());
      _setLocalError(e.code == 'network'
          ? "I was unable to reach the speech service. Check your internet connection."
          : "I was unable to hear you. Please try again.");
      return;
    }
    // A blip: try again in a moment.
    Future<void>.delayed(const Duration(milliseconds: 600), () {
      if (epoch == _voiceEpoch) _maybeListen();
    });
  }

  /// Greets through the warmed session before opening the microphone. This
  /// keeps the owner's first words from reaching Live before "Hello sir".
  Future<void> _listenLive(int epoch) async {
    _listening = true;
    partial = '';
    if (phase != AssistantPhase.listening) {
      _setPhase(AssistantPhase.listening, silent: true);
    }
    var ok = false;
    _liveStarting = true;
    _changed(); // "Connecting…" until it is ready
    if (epoch != _voiceEpoch || !_voiceOn) return;
    // Play the shared cached voice clip while the session warms. A cache
    // miss falls back to the exact active session voice.
    try {
      final openingClip = _openingClip;
      _openingClip = null;
      if (openingClip != null && await openingClip) _openingDue = false;
      if (epoch != _voiceEpoch || !_voiceOn) return;
      if (_openingDue) {
        // Connect first, then finish the greeting before opening the mic.
        // Otherwise buffered speech can arrive at the model before its hello.
        final ready = await _live.warm();
        if (epoch != _voiceEpoch || !_voiceOn) return;
        _openingDue = false;
        if (ready) {
          final greeted = await _greetOnLive(epoch);
          if (epoch != _voiceEpoch || !_voiceOn) return;
          if (!greeted) {
            // If Live could not say the opener, keep the fallback greeting
            // and the rest of this conversation on the same speech path.
            await _live.discard();
            await _greetOnCascade();
          }
          ok = greeted && await _live.start();
        } else {
          await _greetOnCascade();
          ok = false;
        }
        if (epoch != _voiceEpoch || !_voiceOn) return;
        // The missed calls the tap checked for, said after the hello on
        // whichever voice said it (the tap left them to this greeting).
        final check = _missedCheck;
        _missedCheck = null;
        if (check != null) unawaited(_mentionMissedCalls(check));
      } else {
        ok = await _live.start();
      }
    } catch (e) {
      AppLog.add('voice', 'fast voice failed to start: $e');
    } finally {
      _liveStarting = false;
    }
    if (epoch != _voiceEpoch) return; // the conversation ended meanwhile
    if (!_listening) {
      // Stopped on purpose meanwhile (typing, a note, the camera).
      if (ok) unawaited(_liveMade?.pause());
      return;
    }
    if (!ok) {
      _listening = false;
      _liveMode = false;
      _liveGaveUp = true;
      AppLog.add('voice', 'fast voice unavailable — the classic voice listens');
      _maybeListen();
      return;
    }
    if (!_liveMode) AppLog.add('voice', 'fast voice listening');
    _liveMode = true;
    _armLiveQuiet();
    _changed();
  }

  void _armLiveQuiet() {
    _liveQuiet?.cancel();
    _liveQuiet = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!_liveMode || !_voiceOn) {
        _liveQuiet?.cancel();
        _liveQuiet = null;
        return;
      }
      // LISTENING MEANS AN OPEN MICROPHONE (the client's S24 Ultra stuck on
      // "Listening", 2026-09-30): the conversation believes the fast voice
      // listens, but its microphone is closed and nothing is opening it.
      if (_listening &&
          _liveWanted &&
          !_liveStarting &&
          !(_liveMade?.listening ?? false) &&
          !_turnRunning &&
          !_player.playing &&
          _foreground &&
          !_typing &&
          !_deviceFlowActive) {
        AppLog.add('voice', 'listening with no microphone: opening it again');
        _listening = false;
        _maybeListen();
        return;
      }
      if (_turnRunning || _player.playing || (_liveMade?.turnOpen ?? false)) {
        return;
      }
      if (_sessionWaiting || _notes.isNotEmpty) return;
      if (DateTime.now().difference(_lastLifeAt) >= AssistantEngine.quietClose) {
        AppLog.add('voice', 'a minute of quiet — closing the conversation');
        _liveQuiet?.cancel();
        _liveQuiet = null;
        unawaited(_closeAfterQuiet());
      }
    });
  }

  /// A Live turn is under way from here (THINKING or later).
  void _liveTurnBegins() {
    if (_liveTurnRunning) return;
    _liveTurnRunning = true;
    _turnRunning = true;
    replyComplete = false;
    errorMessage = null;
  }

  /// The owner's words on the fast voice, as they are heard.
  void _liveHeard(
    String text, {
    String? delta,
    int? startMs,
    int? endMs,
  }) {
    _lastLifeAt = DateTime.now();
    if (text.isEmpty) return;
    partial = text;
    if (_liveUser == null) {
      // A NEW QUESTION RETIRES THE LAST ANSWER'S CARDS, as a cascade turn
      // does.
      _clearAnswerCards();
      _retireConfirmation(text);
      _maybeAskLocationFor(text);
    }
    if (delta != null && startMs != null && endMs != null) {
      _liveTimedTranscript = true;
      _appendTimedTranscriptDelta(
        TranscriptRole.user,
        delta,
        startMs,
        endMs,
      );
    } else {
      final entry = TranscriptEntry(TranscriptRole.user, text);
      final i = _liveUser == null ? -1 : transcript.lastIndexOf(_liveUser!);
      if (i >= 0) {
        transcript[i] = entry;
      } else if (!_liveTimedTranscript) {
        transcript.add(entry);
      }
      _liveUser = entry;
    }
    _captionLine('you', text);
  }

  void _appendTimedTranscriptDelta(
    TranscriptRole role,
    String delta,
    int startMs,
    int endMs,
  ) {
    if (delta.isEmpty) return;
    if (transcript.isNotEmpty) {
      final last = transcript.last;
      if (last.role == role && last.endMs == startMs) {
        transcript[transcript.length - 1] = TranscriptEntry(
          role,
          '${last.text}$delta',
          startMs: last.startMs,
          endMs: endMs,
        );
        return;
      }
    }
    transcript.add(TranscriptEntry(
      role,
      delta,
      startMs: startMs,
      endMs: endMs,
    ));
  }

  /// Everything the fast voice reports.
  void _onLive(LiveEvent e) {
    // The opening greeting is deliberately requested before microphone
    // startup finishes. Accept its audio/transcript events during that
    // short window instead of dropping the first spoken response.
    if (!_voiceOn || (!_liveMode && !_liveStarting)) {
      // A device action is always answered, or its tool waits 30 s.
      if (e
          case LiveBrain(
            event: BrainDeviceAction(:final tool, :final action, :final respond)
          )) {
        // A picture they asked for is shown even when the conversation
        // closed while it was being made (~15 s; the owner, 2026-10-03:
        // "it's not appearing on the screen").
        final type = '${action['type'] ?? ''}';
        if (type == 'show_image' || type == 'show_video') {
          unawaited(_performForBrain(tool, action, respond));
          return;
        }
        respond(const DeviceOutcome.failed('The conversation had ended.'));
      }
      // The Manager's turn is always answered too, or its tool waits.
      if (e case LiveManager(:final done)) {
        if (!done.isCompleted) done.complete(false);
      }
      return;
    }
    switch (e) {
      case LiveHeard(
          :final text,
          :final delta,
          :final startMs,
          :final endMs
        ):
        _liveHeard(
          text,
          delta: delta,
          startMs: startMs,
          endMs: endMs,
        );
      case LiveThinking():
        _liveTurnBegins();
        _setPhase(AssistantPhase.thinking, silent: true);
      case LiveBrain(:final event):
        _liveTurnBegins();
        switch (event) {
          case BrainToolCall(:final name, :final args):
            _toolStarted(name, args);
            _setPhase(AssistantPhase.responding, silent: true);
          case BrainDeviceAction(:final tool, :final action, :final respond):
            unawaited(_performForBrain(tool, action, respond));
          case BrainNeedsConfirmation(:final tool, :final summary):
            pendingConfirmation = PendingConfirmation(
              action: tool,
              question: summary.trim().isEmpty ? null : summary.trim(),
            );
            HapticFeedback.mediumImpact();
          default:
            break;
        }
      case LiveSpeaking():
        _liveTurnBegins();
        _finishTools();
        // The realtime voice plays on the call, not our player: her words
        // are what turn the orb to speaking.
        if (phase != AssistantPhase.speaking) {
          _setPhase(AssistantPhase.speaking, silent: true);
        }
      case LiveSaid(
          :final text,
          :final delta,
          :final startMs,
          :final endMs
        ):
        _lastLifeAt = DateTime.now();
        _liveTurnBegins();
        _finishTools();
        _captionLine('hari', text);
        if (delta != null && startMs != null && endMs != null) {
          _liveTimedTranscript = true;
          _appendTimedTranscriptDelta(
            TranscriptRole.assistant,
            delta,
            startMs,
            endMs,
          );
          _liveBubble = _liveReply(_liveBubble, text, record: false);
        } else {
          _liveBubble = _liveReply(
            _liveBubble,
            text,
            record: !_liveTimedTranscript,
          );
        }
      case LiveInterrupted():
        _lastLifeAt = DateTime.now();
        replyComplete = true;
        activityLabel.value = null;
        _setPhase(AssistantPhase.listening, silent: true);
      case LiveTurnDone(
          :final user,
          :final reply,
          :final interrupted,
          :final opening
        ):
        // Her hello goes straight to listening (no DONE flash).
        _onLiveTurnDone(user, reply, interrupted || opening);
      case LiveCorrected(:final text):
        final b = _liveBubble;
        final i = b == null ? -1 : transcript.lastIndexOf(b);
        if (i >= 0) {
          transcript[i] = TranscriptEntry(TranscriptRole.assistant, text);
        } else if (transcript.isNotEmpty &&
            transcript.last.role == TranscriptRole.assistant) {
          transcript[transcript.length - 1] =
              TranscriptEntry(TranscriptRole.assistant, text);
        }
        _captionLine('hari', text);
      case LiveManager():
        unawaited(_managerSpeaks(e));
      case LiveFallback():
        _onLiveFallback(e);
    }
    _changed();
  }

  /// A Live turn is over and its last sound heard: DONE, briefly, then
  /// LISTENING (or the goodbye closes the conversation).
  void _onLiveTurnDone(String user, String reply, bool interrupted) {
    _lastLifeAt = DateTime.now();
    _agentsDone();
    // Only a Live turn's own flag: a cascade turn running meanwhile (typed,
    // a note) keeps its own.
    if (_liveTurnRunning) _turnRunning = false;
    _liveTurnRunning = false;
    _finishTools();
    activityLabel.value = null;
    replyComplete = true;
    partial = '';
    final timedTranscript = _liveTimedTranscript;
    if (user.isNotEmpty && !timedTranscript) _liveHeard(user);
    if (reply.isNotEmpty) {
      connected = true;
      _turnFailures = 0;
      if (!interrupted) {
        _liveBubble = _liveReply(
          _liveBubble,
          reply,
          record: !timedTranscript,
        );
        _captionLine('hari', reply);
      }
      _refreshBriefSoon();
    }
    if (user.isNotEmpty && AssistantEngine.isFarewell(user)) _endAfterTurn = true;
    _liveUser = null;
    _liveBubble = null;
    _liveTimedTranscript = false;
    if (_endAfterTurn) {
      _endAfterTurn = false;
      unawaited(_endWhenQuiet());
      return;
    }
    _doneTimer?.cancel();
    if (interrupted || (user.isEmpty && reply.isEmpty)) {
      if (phase != AssistantPhase.listening) {
        _setPhase(AssistantPhase.listening, silent: true);
      }
    } else {
      _setPhase(AssistantPhase.completed, silent: true);
      _doneTimer = Timer(AssistantEngine.liveDoneHold, () {
        _doneTimer = null;
        if (_voiceOn && phase == AssistantPhase.completed) {
          _setPhase(AssistantPhase.listening, silent: true);
        }
      });
    }
    // Notes that waited for this turn (a camera's reading, a message).
    unawaited(_nextNote());
    _maybeListen();
  }

  void _onLiveFallback(LiveFallback f) {
    // NO CONVERSATION, NOTHING TO FALL BACK FROM (2026-11-05, tester: "the
    // response is very very slow" and "after I start the mic, if I stop it,
    // it will not stop"). The warmed session sitting idle after a stop
    // drops on its own; that used to set _liveGaveUp, so the NEXT tap ran
    // the slow classic voice. Idle, it is only closed: the next tap warms
    // a fresh one.
    if (!_voiceOn && !inlineVoice && !_starting) {
      AppLog.add('voice', 'fast voice: ${f.reason} while idle — closed, not given up');
      unawaited(_live.discard().catchError((Object _) {}));
      return;
    }
    AppLog.add('voice',
        'fast voice: ${f.reason}${f.keepLive ? '' : ' — the classic voice from here'}');
    // The server keeps the reason (2026-10-01: "why did Live drop for the
    // client?" could only be answered from the phone's own log).
    unawaited(ApiService.postJson('/ai/live-fallback', {
      'reason': f.reason,
      'keep_live': f.keepLive,
      'build': ApiService.appBuild
    }));
    final liveTurn = _liveTurnRunning;
    _liveTurnRunning = false;
    if (liveTurn) {
      _turnRunning = false;
      _finishTools();
      activityLabel.value = null;
    }
    partial = '';
    final shown = _liveUser;
    _liveUser = null;
    _liveBubble = null;
    Future<void> micFree = Future.value();
    if (!f.keepLive) {
      _liveMode = false;
      _liveGaveUp = true;
      _listening = false;
      _liveQuiet?.cancel();
      _liveQuiet = null;
      // Its microphone lets go before the phone's recogniser opens: one
      // capture at a time, or the recogniser hears silence (2026-09-30).
      // WAITED FOR below (2026-10-01): the stop can take up to 3 s, and
      // a recogniser opened meanwhile heard nothing.
      micFree = (_liveMade?.stop() ?? Future<void>.value())
          .timeout(const Duration(seconds: 4))
          .catchError((Object _) {});
    }
    final words = f.words;
    final line = f.line;
    if (words != null &&
        words.isNotEmpty &&
        f.keepLive &&
        _live.fragmentGuard &&
        AssistantEngine.looksUnfinished(words)) {
      // HALF A SENTENCE IS NOT A QUESTION (client's phone, 2026-10-01):
      // "Tell me the", "Can you tell me about Dr.", "He is" reached the
      // cascade while he was still talking, and two answers came back.
      // Live stays open and hears the rest; the cascade keeps quiet.
      AppLog.add(
          'voice', 'fast voice: "$words" is unfinished — waiting for the rest');
      if (shown != null) transcript.remove(shown);
      if (!_turnRunning) {
        replyComplete = true;
        if (_voiceOn && phase != AssistantPhase.listening) {
          _setPhase(AssistantPhase.listening, silent: true);
        }
        final epoch = _voiceEpoch;
        unawaited(micFree.whenComplete(() {
          if (epoch == _voiceEpoch) _maybeListen();
        }));
      }
      return;
    }
    if (words != null && words.isNotEmpty) {
      // Its bubble is the cascade turn's own now.
      if (shown != null) transcript.remove(shown);
      unawaited(_runTurn(words, mode: BrainMode.voice));
      return;
    }
    if (line != null && line.isNotEmpty) {
      transcript.add(TranscriptEntry(TranscriptRole.assistant, line));
      _captionLine('hari', line);
      replyComplete = true;
      unawaited(_speakDirect(line));
      return;
    }
    // A cascade turn still running (typed, a note) listens when it ends.
    if (_turnRunning) return;
    replyComplete = true;
    if (_endAfterTurn) {
      // end_conversation, or a goodbye, on a turn that ended this way.
      _endAfterTurn = false;
      unawaited(_endWhenQuiet());
      return;
    }
    if (_voiceOn && phase != AssistantPhase.listening) {
      _setPhase(AssistantPhase.listening, silent: true);
    }
    final epoch = _voiceEpoch;
    unawaited(micFree.whenComplete(() {
      if (epoch == _voiceEpoch) _maybeListen();
    }));
  }

  /// Listens for the owner's next words — when the conversation is on and
  /// nothing else owns the microphone or the turn.
  void _maybeListen() {
    if (!_voiceOn || _listening || _turnRunning) return;
    if (_typing || _deviceFlowActive || !_foreground) return;
    if (PhoneStateGuard.instance.inCall) return;
    // Never over her voice: _onPlayback comes back here when she is done.
    if (_player.playing) return;
    if (_notes.isNotEmpty) {
      unawaited(_nextNote());
      return;
    }
    if (DateTime.now().difference(_lastLifeAt) >= AssistantEngine.quietClose &&
        !_sessionWaiting) {
      AppLog.add('voice', 'a minute of quiet — closing the conversation');
      unawaited(_closeAfterQuiet());
      return;
    }
    if (_liveWanted) {
      unawaited(_listenLive(_voiceEpoch));
      return;
    }
    unawaited(_listenOnce(_voiceEpoch));
  }
}

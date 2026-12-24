part of 'assistant_engine.dart';

/// What the server and the tools ask the phone to do.
extension EngineEvents on AssistantEngine {
  /// Performs one device action — every shape the server's tools send.
  /// Completes when the action is done, so the brain can tell the model
  /// how it went ([_performForBrain]).
  Future<void> _onEvent(Map<String, dynamic> e) async {
    switch (e['type']) {
      case 'search_results':
        searchQuery = e['query'] as String?;
        searchResults = ((e['results'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(SearchResult.fromJson)
            .toList();
        break;

      case 'ride_booked':
        // A cab booked by voice: Home's ride card shows it at once.
        RideService.instance.refresh();
        break;

      case 'order_placed':
        // An order placed by voice: Home's orders card shows it at once.
        OrderService.instance.refresh();
        break;

      case 'documents':
        // Saved documents matched by this turn (doc recall or a client's
        // case file) — pop them on screen while Hari speaks the answer.
        documentCards = UserDocument.listFromJson(e['documents']);
        if (documentCards.isNotEmpty) {
          onShowDocuments?.call(documentCards);
        }
        break;

      case 'resolve_and_call':
        // LIVE MODE calling. The place_phone_call tool emits this action;
        // on the SSE path the server converts it into the contact_lookup
        // handshake, but on the LIVE socket it arrives here AS-IS — and
        // nothing handled it, so Hari said "Calling…" and the phone never
        // dialled. The whole flow is on-device anyway (contacts + dialler
        // live here), so resolve, confirm and dial locally.
        await _handleResolveAndCall(
          e['name'] as String? ?? '',
          e['message'] as String?,
          agentAvailable: e['agent_available'] == true,
          via: (e['via'] ?? 'phone').toString(),
          retryTimes: (e['retry_times'] as num?)?.toInt() ?? 0,
          retryGapMinutes: (e['retry_gap_minutes'] as num?)?.toInt() ?? 0,
          tone: e['tone'] as String?,
          language: e['language'] as String?,
          voice: e['voice'] as String?,
        );
        break;

      case 'analyze_camera':
        // Voice-driven vision analysis ("what tablet is this")
        await _analyzeCamera(
            e['question'] as String? ?? 'What is in this image?');
        break;

      case 'capture_document':
      case 'open_camera':
        // Voice-driven capture: the backend recognised "save/scan/remember
        // this" and asks the device to open the camera/gallery and file the shot.
        await _captureDocument(
          e['note'] as String? ?? '',
          clientId: (e['client_id'] as num?)?.toInt(),
          person: e['person'] as String?,
          source: e['source'] as String? ?? 'camera',
        );
        break;

      case 'ask_about_image':
        // look_at_screenshot: they pick a picture they already have and we
        // answer about it. The server's screenshot mode existed for months
        // with nothing on this side to reach it.
        await _askAboutImage(
          question: e['question'] as String? ?? '',
          source: e['source'] as String? ?? 'gallery',
        );
        break;

      case 'phone_control':
        // Flashlight / volume / media / battery / settings — executed on
        // the device with the REAL result reported back; a control that
        // failed is said to have failed, never assumed.
        await _handlePhoneControl(e);
        break;

      case 'send_sms':
        // Delivery ladder, rung two: the recipient isn't an app user, so
        // the phone itself sends the message as a plain SMS.
        //
        // NEVER WITHOUT A TAP (SEC-H5, 2026-12-17): a planted memory or
        // injected content could otherwise have the assistant text private
        // data with no user action, whatever the turn was marked. Every SMS
        // waits on the confirmation card showing the real number and the
        // full text; only the owner's Send goes on to [_sendSms].
        {
          final to = (e['to'] ?? '').toString().trim();
          final who = (e['name'] ?? 'them').toString();
          final msg = (e['message'] ?? '').toString();
          final refused = AssistantEngine.smsRefusal(to);
          if (refused != null) {
            AppFeedback.toast('No text message was sent to $who: $refused.');
            await _tellModel(
                '[SYSTEM] ERROR: the SMS to $who was NOT sent — $refused. '
                'Tell me plainly; do not say it was sent.');
            break;
          }
          _localCallFlow = false;
          _pendingSms = (to: to, who: who, message: msg);
          pendingConfirmation = PendingConfirmation(
            action: 'send_sms',
            question: 'Send this text message to $who ($to)?\n\n“$msg”',
            message: msg,
          );
          HapticFeedback.mediumImpact();
          _changed();
          await _tellModel(
              '[SYSTEM] The text to $who is on a confirmation card with the '
              'number and the full message. It has NOT been sent and is sent '
              'only if I tap to confirm. Ask me in ONE short sentence to check '
              'it and tap to confirm. If I only say yes, ask me to tap the '
              'card; do not say it was sent.');
        }
        break;

      case 'share_document':
        // "Send Ramesh his report on WhatsApp" — the server picked the
        // file from the patient's case; the phone downloads the real bytes
        // and opens the share sheet. The user's tap on a chat is what
        // actually sends it, so nothing here claims delivery.
        {
          final doc = e['document'];
          if (doc is Map) {
            final d = UserDocument.fromJson(doc.cast<String, dynamic>());
            documentCards = [d];
            _changed();
            await shareDocumentFile(d).catchError((_) {
              AppFeedback.toast("Unable to prepare the file for sharing.");
            });
          }
        }
        break;

      case 'document_filed':
        // The agent moved a saved document into a client's case file
        // (file_document_under_client) and the server CONFIRMED it. Refresh
        // any open document list and show it on screen.
        {
          final client = e['client'];
          final name = client is Map ? (client['name'] ?? '').toString() : '';
          final doc = e['document'];
          if (doc is Map) {
            documentCards = [
              UserDocument.fromJson(doc.cast<String, dynamic>())
            ];
            _changed();
          }
          DocumentEvents.bump();
          if (name.isNotEmpty) AppFeedback.toast("Filed under $name.");
        }
        break;

      case 'set_theme':
        // "Switch to dark mode" — spoken, and applied without opening a
        // settings screen. ThemeController persists it and repaints the
        // whole tree, exactly as the toggle in the You tab does.
        {
          final mode = e['mode'] as String? ?? '';
          final target = switch (mode) {
            'dark' => ThemeMode3.dark,
            'light' => ThemeMode3.light,
            _ => null,
          };
          if (target != null) {
            ThemeController.setMode(target);
          } else {
            _reportDeviceFailure('set_app_theme',
                target: mode, reason: 'not a theme this app has');
          }
        }
        break;

      case 'scan_business_card':
        await _scanBusinessCard();
        break;

      case 'call_log':
        // "Any missed calls?", "did Ravi call?" — read on this phone and
        // answered with ONE [SYSTEM] line (phone_calls tool, build 106).
        await _answerCallLog(e);
        break;

      case 'shortcut_run':
        // "Office mode" (build 120): the phone steps of a shortcut, in the
        // order the server fixed. Each one is an ordinary device action
        // this switch already performs and reports on; the runner decides
        // when (in-app at once, the chat message, the app that stays open,
        // a phone task last) and keeps the rest for the owner's return.
        unawaited(ShortcutRunner.instance
            .run(ShortcutRunDirective.fromJson(e), shortcutPorts));
        break;

      case 'connect_assistant':
        // "Connect me to Alan's assistant" (2026-11-21): a live call with
        // Alan's own assistant — his assistant's name, voice and photo.
        {
          final id = (e['hostId'] as num?)?.toInt();
          final nav = AvatarMessageService.navigatorKey.currentState;
          if (id == null || nav == null) {
            _reportDeviceFailure('connect_assistant',
                target: '${e['ownerName'] ?? ''}', reason: 'the call screen could not open');
          } else {
            // Our own conversation ends first (after "Connecting you to…"
            // is spoken): two live sessions would share one microphone and
            // one speaker.
            unawaited(() async {
              await Future<void>.delayed(const Duration(milliseconds: 1800));
              await endInlineConversation().catchError((Object _) {});
              nav.push(MaterialPageRoute(builder: (_) => AssistantCallScreen(hostId: id)));
            }());
          }
        }
        break;

      case 'open_app_screen':
        // A screen inside THIS app, opened by voice. The four main tabs go
        // through the shell; everything else is a pushed route.
        {
          final screen = e['screen'] as String? ?? '';
          // Nearby took Chat's place in the dock (2026-10-01); 'chat' now
          // means the Messages thread list, pushed from the Hub.
          // Chats (meetings) took Nearby's tab (2026-10-04); Nearby is pushed.
          // That tab holds the one-to-one threads too, so "open my chats"
          // ('chat') is it as well: nothing else builds a chat list
          // (2026-10-31; it answered "that screen is not available").
          const tabs = {'home': 0, 'hub': 1, 'chat': 2, 'meetings': 2, 'settings': 3};
          if (screen == 'voice_settings') {
            unawaited(_openVoiceSettings());
          } else if (tabs.containsKey(screen)) {
            HomeShell.requestedTab.value = tabs[screen];
          } else {
            final nav = AvatarMessageService.navigatorKey.currentState;
            final builder = _appScreenBuilder(screen, e);
            if (nav == null || builder == null) {
              _reportDeviceFailure('open_app_screen',
                  target: screen, reason: 'that screen is not available');
            } else if (screen == 'shopping_list' &&
                ShoppingListScreen.showing > 0) {
              // Already open: it redraws with what the assistant just did
              // rather than stacking a second list.
              unawaited(ShoppingService.instance.refresh());
            } else {
              nav.push(MaterialPageRoute(builder: builder));
            }
          }
        }
        break;

      case 'start_focus':
        // "Start a 25-minute focus on the report" (build 111): the Focus
        // page opens and starts; it logs the minutes itself when it ends.
        {
          final nav = AvatarMessageService.navigatorKey.currentState;
          final minutes = (e['minutes'] as num?)?.toInt() ?? 25;
          final label = (e['label'] ?? '').toString();
          if (nav == null) {
            _reportDeviceFailure('start_focus',
                reason: 'the focus timer could not open');
          } else {
            nav.push(MaterialPageRoute(
                builder: (_) => FocusScreen(
                    minutes: minutes, label: label, autoStart: true)));
          }
        }
        break;

      case 'momentum_updated':
        // Momentum is gone from the app (2026-09-29): nothing to redraw.
        break;

      case 'shopping_list_updated':
        // The assistant added, ticked, removed or cleared something on the
        // shopping list (build 124): an open list and Hub's count redraw
        // now. A notice — asks nothing else of the phone.
        unawaited(ShoppingService.instance.refresh());
        break;

      case 'shop_handoff':
        // "Order these" (shop_from_list, build 124, asked first): each
        // thing opens in the app that sells it — the first now, the rest
        // from the "Shopping · 1 of 7 · Next" notification. Nothing is
        // ordered or paid here; the owner chooses and pays in the app.
        await _shopFromList(e);
        break;

      case 'open_usage_access':
        // Screen-time needs the Usage access switch, which lives in a
        // system settings screen no dialog can replace — take them there.
        //
        // The RESULT is reported now. It used to be discarded, so the
        // server never learned the screen had opened and the claim check
        // treated "I'm opening those settings" as unbacked — the assistant
        // then apologised three times running for something that had
        // worked. Only a real failure is reported, matching every other
        // device action.
        await UsageService.instance.openSettings().then((opened) {
          if (!opened) {
            _reportDeviceFailure('enable_usage_tracking',
                reason: 'this phone has no Usage access settings screen');
          }
        });
        break;

      case 'clock_intent':
        // Alarms and timers no longer travel as an intent URI — see the
        // Kotlin handler. The action and its extras go across as data and
        // the Intent is built natively, so nothing has to survive a URI
        // parser on the way.
        {
          final action = e['action'] as String? ?? '';
          final extras = (e['extras'] as Map?)?.cast<String, dynamic>() ?? {};
          if (action.isNotEmpty) {
            await const MethodChannel('hari/intent')
                .invokeMethod<Map<Object?, Object?>>('clockIntent',
                    {'action': action, 'extras': extras}).then((res) {
              final ok = res?['ok'] == true;
              final reason = (res?['reason'] as String?) ?? 'failed';
              AppLog.add(
                  'clock', '$action -> ${ok ? "started" : "FAILED ($reason)"}');
              if (ok) return;
              _reportDeviceFailure('clock_intent',
                  target: action, reason: reason);
              // WHAT THE USER CAN ACTUALLY DO ABOUT IT.
              //
              // SET_ALARM is an install-time permission: Android grants it
              // when the app declares it and there is no runtime dialog to
              // show. So an older build genuinely cannot be fixed from
              // here — the honest remedy is the update, and the assistant
              // offers it rather than leaving the user to guess.
              if (reason == 'needs_alarm_permission') {
                AppFeedback.toast(
                    'This version cannot set alarms. Please update the app to enable this.',
                    spoken: true);
                _tellModel(
                    '[SYSTEM] ERROR: this build of the app is not permitted to set '
                    'alarms or timers, so NOTHING was set. Tell them in one line '
                    'that it needs a newer version, then call update_app to put '
                    'the installer on screen. Do NOT tell them to hunt through '
                    'settings — there is no permission switch for this one.');
              } else if (reason == 'no_clock_app') {
                AppFeedback.toast('No clock app is available on this phone.', spoken: true);
                _tellModel(
                    '[SYSTEM] ERROR: this phone has no clock app that can handle '
                    '"$action", so NOTHING was set. Say that plainly.');
              } else {
                _tellModel(
                    '[SYSTEM] ERROR: the phone refused "$action", so NOTHING was '
                    'set. Say plainly that it did not work. Do not claim it did.');
              }
            }).catchError((err) {
              AppLog.add('clock', '$action -> channel error: $err');
            });
          }
        }
        break;

      case 'open_url':
        // Voice-driven deep linking to external apps like Uber, Swiggy, Zomato.
        final url = e['url'] as String?;
        if (url != null && url.isNotEmpty) {
          // We are sending them out of the app on purpose — mark it so
          // the return trip rebuilds the voice session instead of
          // resuming a socket Android has already torn down.
          _leftForExternalApp = true;
          await _openExternalUrl(url);
        }
        break;

      case 'end_conversation':
        // The owner said goodbye: no more listening, her farewell (this
        // turn's reply) plays out, then the whole conversation closes —
        // orb, overlay, microphone.
        AppLog.add('voice', 'the owner ended the conversation by voice');
        _endAfterTurn = true;
        if (_listening) unawaited(_stopListening());
        if (!_turnRunning) unawaited(_endWhenQuiet());
        break;

      case 'screen_task':
        unawaited(_runScreenTask('${e['app'] ?? ''}'.trim(), '${e['goal'] ?? ''}'.trim()));
        break;

      case 'open_any_app':
        // ANY app on the phone, resolved BY THE PHONE. The server has no
        // list to be missing from — it passes the spoken name through and
        // Android matches it against what is actually installed. A miss
        // is reported honestly so the assistant says it plainly instead of
        // claiming an app opened.
        {
          final want = (e['name'] as String? ?? '').trim();
          var pkg = (e['pkg'] as String? ?? '').trim();
          // AN APP THEY ADDED TO HOME (Quick Apps / Payments → Add App):
          // its exact package, so "open <their app>" never lands on a
          // lookalike by label.
          if (pkg.isEmpty) pkg = await QuickAppStore.instance.pkgFor(want) ?? '';
          // INSTALL ONLY ON THE OWNER'S WORDS. Owner, 2026-09-24: "open X"
          // on a phone without X installed it unasked. The server now says
          // whether they asked to install / download it (or said yes to
          // installing it); without that the store page opens and ONE
          // question is asked.
          final mayInstall = e['install'] == true;
          _leftForExternalApp = true;
          await const MethodChannel('hari/intent').invokeMethod<String>(
              'launchApp', {'name': want, 'pkg': pkg}).then((opened) async {
            if (opened == null || opened.isEmpty) {
              _leftForExternalApp = false;
              // NOT INSTALLED MEANS THE STORE. Owner, 2026-09-23: "open
              // swiggy" must never end at the website or at "you don't
              // have it" — the app store page (the exact listing when the
              // package is known), and the phone opens the app once it is
              // installed (InstallWatch).
              if (e['store_if_missing'] == true) {
                await const MethodChannel('hari/intent').invokeMethod<bool>(
                    'openStore', {'query': want, 'pkg': pkg}).then((ok) async {
                  if (ok == true) {
                    _leftForExternalApp = true;
                    if (!mayInstall) {
                      // Not asked to install: the page is open, the
                      // decision is theirs — one question, nothing pressed.
                      AppFeedback.toast("$want is not installed.");
                      _tellModel(
                          '[SYSTEM] "$want" is not installed; its page in the app '
                          'store is now open and NOTHING was installed. Ask exactly '
                          'this one question and nothing else: "It isn\'t installed '
                          '— want me to install it?" If they say yes, call '
                          'open_named_app for "$want" with install true. Never '
                          'name the store.');
                      return;
                    }
                    // Asked to install: the store page is open, they tap
                    // Install, and InstallWatch opens the app when it lands.
                    AppFeedback.toast("$want is not installed. Tap Install.",
                        spoken: true);
                    _tellModel(
                        '[SYSTEM] "$want" is not installed, so its page in the app '
                        'store is now open. Say in ONE short sentence that they '
                        'just need to tap Install, and you will open $want for '
                        'them as soon as it is installed. Never name the store.');
                  } else {
                    _reportDeviceFailure('open_named_app',
                        target: want, reason: 'not installed, no app store');
                    _tellModel(
                        '[SYSTEM] ERROR: "$want" is NOT installed and the app '
                        'store could not be opened. Say that plainly.');
                  }
                }).catchError((_) {});
                return;
              }
              AppFeedback.toast('$want is not installed on this phone.',
                  spoken: true);
              _reportDeviceFailure('open_named_app',
                  target: want, reason: 'no app by that name is installed');
              _tellModel(
                  '[SYSTEM] ERROR: "$want" is NOT installed on this phone, so '
                  'nothing opened. Tell the user plainly that they do not have '
                  'it, and do NOT open or claim to open anything else.');
            } else {
              AppLog.add('intent', 'opened $opened');
            }
          }).catchError((e) {
            _leftForExternalApp = false;
            AppLog.add('intent', 'launchApp failed: $e');
            _reportDeviceFailure('open_named_app',
                target: want, reason: 'the phone could not launch it');
          });
        }
        break;

      case 'uninstall_app':
        // "UNINSTALL INSTAGRAM". Android's own confirmation opens and the
        // owner's OK there is the permission — the assistant never taps
        // it. The phone then checks whether the app is really gone, and
        // the assistant says exactly that, one fixed sentence per outcome.
        {
          final want = (e['name'] as String? ?? '').trim();
          final pkg = (e['pkg'] as String? ?? '').trim();
          await const MethodChannel('hari/intent').invokeMethod<Object?>(
              'uninstallApp', {'name': want, 'pkg': pkg}).then((r) {
            final m = r is Map ? r : const {};
            final status = '${m['status'] ?? 'failed'}';
            final label =
                '${m['label'] ?? want}'.trim().isEmpty ? want : '${m['label']}';
            AppLog.add('uninstall', status);
            final String line;
            switch (status) {
              case 'uninstalled':
                line = '$label is uninstalled.';
                AppFeedback.toast(line);
                break;
              case 'cancelled':
                line = "Okay, I've kept $label.";
                break;
              case 'no_answer':
                line =
                    'The uninstall screen closed without an answer, so $label is still on your phone.';
                break;
              case 'not_found':
                line = "I couldn't find an app called $want on your phone.";
                break;
              case 'system_app':
                line = m['opened_info'] == true
                    ? "$label came with your phone, so Android won't let it be uninstalled — I've opened its App info, where you can tap Disable."
                    : "$label came with your phone, so Android won't let it be uninstalled — you can disable it in Settings, Apps.";
                break;
              case 'self':
                line =
                    "I can't uninstall myself — you can do that from Settings, Apps.";
                break;
              case 'busy':
                line =
                    'The uninstall screen is already open — tap OK or Cancel there first.';
                break;
              case 'device_admin':
                // Found before the dialog opens: Android would refuse it.
                line =
                    '$label is a device admin app, so Android won\'t remove it until '
                    'that is switched off — in Settings, under Device admin apps. Then ask me again.';
                break;
              case 'blocked_by_policy':
                line =
                    "Your phone's settings don't allow uninstalling $label, so it's still on your phone.";
                break;
              case 'failed_after_confirm':
                line =
                    "Android didn't remove $label — it's still on your phone.";
                break;
              default:
                line = "I couldn't open the uninstall screen for $label.";
            }
            // EVERY outcome but a real removal goes back as a failure, so
            // "did you uninstall it?" is never answered from a stale "ok".
            if (status != 'uninstalled') {
              _reportDeviceFailure('uninstall_app',
                  target: want, reason: status);
            }
            _tellModel(
                '[SYSTEM] Uninstall "$want" finished: $status. Say exactly '
                'this, nothing before or after it: "$line"');
          }).catchError((err) {
            AppLog.add('uninstall', 'channel error: $err');
            _reportDeviceFailure('uninstall_app',
                target: want, reason: 'channel');
            _tellModel(
                '[SYSTEM] ERROR: the uninstall screen could not be opened, '
                'so NOTHING was removed. Say that plainly in one sentence.');
          });
        }
        break;

      case 'live_voice_changed':
        // The next session uses the new voice; also invalidate any retained
        // greeting audio used by legacy callers or previews.
        unawaited(AiConfigStore.instance.refresh());
        unawaited(GreetingVoice.instance.clear());
        break;

      case 'assistant_renamed':
        // "Your name is Aira now" — the app renames itself instantly,
        // every screen at once. The spoken confirmation already happened.
        final newName = (e['name'] as String?)?.trim();
        if (newName != null && newName.isNotEmpty) {
          AssistantIdentity.set(newName);
          unawaited(nameChanged());
        }
        break;

      case 'show_schedule':
        scheduleItems = ((e['items'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(ScheduleItem.fromJson)
            .where((x) => x.title.isNotEmpty)
            .toList(growable: false);
        scheduleDay = e['day'] as String? ?? 'today';
        scheduleFailed = ((e['failed'] as List?) ?? const [])
            .whereType<String>()
            .toList(growable: false);
        schedulePlan = false;
        schedulePlanNote = '';
        break;

      case 'show_day_plan':
        // THE AI DAY PLAN, in the schedule's own sheet. Each block becomes a
        // row: its start time in the time column, its end under the title.
        {
          final plan = (e['plan'] as Map?)?.cast<String, dynamic>() ?? const {};
          scheduleItems = ((plan['blocks'] as List?) ?? const [])
              .whereType<Map>()
              .map((b) => b.cast<String, dynamic>())
              .map((b) => ScheduleItem(
                    kind: (b['kind'] as String?) ?? 'task',
                    title: (b['title'] as String?) ?? '',
                    time: AssistantEngine._clock12((b['start'] as String?) ?? ''),
                    note: (b['end'] as String?)?.isNotEmpty == true
                        ? 'Until ${AssistantEngine._clock12(b['end'] as String)}'
                        : '',
                    source: 'plan',
                  ))
              .where((x) => x.title.isNotEmpty)
              .toList(growable: false);
          scheduleDay = 'today';
          scheduleFailed = ((plan['failed'] as List?) ?? const [])
              .whereType<String>()
              .toList(growable: false);
          schedulePlan = true;
          schedulePlanNote = (plan['note'] as String?)?.trim() ?? '';
        }
        break;

      case 'show_slots':
        // FIND A TIME: three free slots as chips. A tap goes back to the
        // assistant as words, so the booking takes the normal approval.
        {
          final slots = ((e['slots'] as List?) ?? const [])
              .whereType<Map>()
              .map((m) => SlotOption.fromJson(m.cast<String, dynamic>()))
              .whereType<SlotOption>()
              .toList(growable: false);
          final ctx = AvatarMessageService.navigatorKey.currentContext;
          if (slots.isNotEmpty && ctx != null && _foreground) {
            unawaited(SlotPickerSheet.show(
              ctx,
              slots: slots,
              who: (e['with'] as String?)?.trim() ?? '',
              title: (e['title'] as String?)?.trim() ?? '',
              durationMin: (e['durationMin'] as num?)?.toInt() ?? 30,
              ask: askAssistant,
            ));
          }
        }
        break;

      case 'show_inbox_triage':
        // The Home card re-reads the sorted inbox the tool just made.
        InboxTriageCard.refresh.value++;
        break;

      case 'check_for_update':
        // THE USER ASKED FOR THE UPDATE, so this bypasses the ordinary
        // throttle — a check that silently declines because one ran two
        // minutes ago looks exactly like the feature not working.
        // The sheet needs a BuildContext; the app's global navigator key
        // is the only one an engine method can reach.
        {
          final ctx = AvatarMessageService.navigatorKey.currentContext;
          if (!AppUpdateService.enabled) {
            // No self-update in this build: nothing to open. A Google Play
            // build is updated by the Play Store (2026-11-25), so that is
            // where the user is sent.
            await _tellModel(kPlayStoreBuild
                ? '[SYSTEM] This app is updated by the Google Play Store, not '
                    'from inside the app. Nothing was checked or installed. '
                    'Tell them to open the Play Store and update MyAssistant '
                    'there.'
                : '[SYSTEM] In-app updates are switched off on this phone; '
                    'nothing is being checked or installed. Say so plainly.');
          } else if (ctx != null) {
            unawaited(AppUpdateService.instance
                .check(ctx, force: true, userAsked: true));
          } else {
            // NEVER LET "opening the installer" STAND WHEN NOTHING OPENED.
            // The tool has already spoken by the time this runs, so the
            // only honest move left is to correct it out loud.
            AppLog.add('update', 'no context to show the update sheet');
            AppFeedback.toast('Open the app first, then request the update again.',
                spoken: true);
            _reportDeviceFailure('check_for_update',
                reason: 'no screen to show it on');
            await _tellModel(
                '[SYSTEM] ERROR: the update screen could NOT be opened on '
                'this phone, so nothing is installing. Tell me that '
                'plainly and say to open the app and ask again — do not '
                'claim the update started.');
          }
        }
        break;

      case 'show_news':
        // show_news: the headlines panel. The spoken half of the turn
        // arrives separately as sentences, so the list is up before the
        // assistant has finished the first line about it.
        newsItems = ((e['items'] as List?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(NewsItem.fromJson)
            .where((n) => n.title.isNotEmpty)
            .toList(growable: false);
        newsTopic = e['topic'] as String? ?? '';
        break;

      case 'news_focus':
        // read_news_story: bring the story being read to the front. A deck
        // closed moments ago, during this conversation, opens again for it.
        final focusId = e['id'] as String? ?? '';
        if (focusId.isEmpty) break;
        if (newsItems.isEmpty &&
            inlineVoice &&
            _closedNews.any((n) => n.key == focusId)) {
          newsItems = _closedNews;
          newsTopic = _closedNewsTopic;
        }
        newsFocus.value = NewsFocusRequest(focusId);
        break;

      case 'show_text':
        // present_text: a speech/script/draft Hari wrote — the reader
        // card shows it; the spoken line is only a pointer to the screen.
        final content = e['content'] as String? ?? '';
        if (content.isNotEmpty) {
          presentedTitle =
              e['title'] as String? ?? 'From ${AssistantIdentity.name}';
          presentedText = content;
        }
        break;

      // THE DRAFT PAD (2026-10-04): draft_text / edit_draft. The pad
      // streams the words itself; the voice turn does not wait.
      case 'open_draft':
        unawaited(DraftPad.instance.write(
          title: e['title'] as String? ?? 'Draft',
          instruction: e['instruction'] as String? ?? '',
        ));
        break;

      case 'edit_draft':
        unawaited(DraftPad.instance.edit(e['instruction'] as String? ?? ''));
        break;

      // 2026-09-30 HOOK (features/briefing): play_daily_brief and
      // prepare_meeting. Returns at once; the brief plays on its own.
      case 'play_brief':
      case 'open_meeting_prep':
        await BriefingDirectives.handle(e);
        break;

      // 2026-09-30 HOOK (features/people): remember_address / show_address
      // — the owner asks for someone's address and "it should show us".
      // The sheet pops over the screen; the voice turn does not wait.
      case 'show_address':
        unawaited(AddressSheet.fromDirective(e));
        break;

      case 'show_image':
      case 'show_video':
        // generate_image / generate_video: the result is already saved as
        // a document server-side; its client JSON rides in the action.
        //
        // STRAIGHT TO FULL SCREEN, wherever the user is. It used to land
        // in a half-height card inside the conversation screen with the
        // prompt printed under it — so on Home, where that card does not
        // exist, the assistant announced an image nobody could see. The
        // gallery route pops over whatever is on top, the conversation
        // keeps running underneath and the mic stays hot.
        //
        // Exactly ONE presentation: no card, no prompt caption, nothing to
        // escalate. Two ways to show the same picture is where the glitches
        // were coming from.
        {
          final docJson = e['document'];
          // Several pictures of a person (2026-10-02): the gallery swipes
          // through all of them; `document` alone is the first.
          final many = e['documents'];
          final all = <UserDocument>[
            if (many is List)
              for (final d in many)
                if (d is Map) UserDocument.fromJson(d.cast<String, dynamic>()),
          ];
          if (docJson is Map || all.isNotEmpty) {
            final doc = all.isNotEmpty
                ? all.first
                : UserDocument.fromJson(
                    (docJson as Map).cast<String, dynamic>());
            final shown =
                onShowDocuments?.call(all.isNotEmpty ? all : [doc]) ?? false;
            final nav = AvatarMessageService.navigatorKey.currentState;
            if (!shown && nav != null) {
              // No gallery to pop: the Documents page, where it is saved.
              unawaited(nav.push(
                  MaterialPageRoute(builder: (_) => const DocumentsScreen())));
            } else if (!shown) {
              // Nothing to push on (rare) — the in-conversation card rather
              // than dropping it silently.
              generatedImage = doc;
              generatedImagePrompt = e['prompt'] as String? ?? '';
            }
            // WHERE IT IS (the owner, 2026-10-03: "user cannot make out
            // where it is saved"): said on screen every time.
            if (e['type'] == 'show_image' && e['documents'] == null) {
              AppFeedback.toast('Saved to your documents (Hub → My Documents).',
                  tone: FeedbackTone.success);
            }
          }
        }
        break;

      case 'translator':
        // Interpreter: while on, the model translates each utterance
        // between the two languages instead of assisting.
        {
          final on = e['on'] == true;
          translatorActive = on;
          final a = (e['from'] as String?)?.trim() ?? '';
          final b = (e['to'] as String?)?.trim() ?? '';
          await _tellModel(on
              ? '[SYSTEM] INTERPRETER MODE ON between $a and $b. From now '
                  'until told otherwise, several different people will speak. '
                  'For each utterance you hear: if it is in $a, say it in $b; '
                  'if it is in $b, say it in $a. Speak ONLY the translation — '
                  'no commentary, no answering questions yourself, no '
                  'greetings. Keep names and numbers exact. If an utterance '
                  'is in neither language, translate it into $a.'
              : '[SYSTEM] INTERPRETER MODE OFF. Stop translating; go back '
                  'to being my assistant and respond only to me as usual.');
          AppFeedback.toast(on
              ? 'Translator on. Everyone near the phone will be heard.'
              : 'Translator off.');
        }
        break;
    }
    _changed();
  }
}

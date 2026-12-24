import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'get_started_card.dart';
import 'package:flutter/services.dart';

import '../../core/log.dart';
import '../../design/motion.dart';
import '../../design/neon_tokens.dart';
import '../../design/neon_widgets.dart';
import '../../models/brief.dart';
import '../../models/news_item.dart';
import '../../screens/calendar_screen.dart';
import '../../screens/documents_screen.dart';
import '../../screens/news_screen.dart';
import '../../screens/news_story_screen.dart';
import '../../screens/pro_assistant_screen.dart';
import '../../screens/reminders_screen.dart';
import '../../services/app_feedback.dart';
import '../../services/auth_service.dart';
import '../../services/brief_service.dart';
import '../../services/persona.dart';
import '../../services/call_history.dart';
import '../../services/missed_calls_service.dart';
import '../../widgets/neon_cards.dart';
import '../../widgets/whats_new_card.dart';
import '../assistant/state/assistant_engine.dart';
import '../briefing/brief_player.dart';
import '../jyotish/jyotish_card.dart';
import '../meeting_prep/meeting_prep_sheet.dart';
import 'messages_card.dart';
import 'appointment_strip.dart';
import '../pricecompare/price_compare_section.dart';
import '../shopping/shopping_list_screen.dart';
import '../shopping/shopping_service.dart';
import 'home_extras.dart';
import 'home_redesign.dart';
import 'pro_banners.dart';
import 'quick_tools.dart';
import 'upload_files_card.dart';
import 'popular_apps.dart';
import 'quick_apps.dart';
import 'home_feed.dart';
import 'home_memory.dart';
import 'home_layout.dart';
import 'ride_strip.dart';
import 'order_strip.dart';
import 'my_assistant_banner.dart';
import 'connect_card.dart';
import '../../screens/connect/assistants_screen.dart';
import '../../screens/workspace/workspace_screen.dart';
import 'package:myassistant/design/own_fill.dart';

/// A button's background work failed: logged, and said in a toast (there is
/// no screen context down here).
void _said(String what, Object e) {
  AppLog.add('home', '$what -> $e');
  AppFeedback.show(what, tone: FeedbackTone.error);
}

/// What Home's buttons do. The real ones by default; tests hand in their
/// own, so a widget test never reaches the network, the dialer or the mic.
class HomeActions {
  const HomeActions();

  Future<bool> completeReminder(AgendaItem a) =>
      BriefService.instance.completeReminder(a);
  Future<bool> moveReminder(AgendaItem a, DateTime to) =>
      BriefService.instance.moveReminder(a, to);
  Future<bool> completePromise(PromiseItem p) =>
      BriefService.instance.completePromise(p);

  /// The owner's tap is the go-ahead: it dials straight away (the Missed
  /// calls card always worked this way).
  void callBack(CallEntry c) => unawaited(AssistantEngine.instance
      .callBackMissed(c)
      .catchError((Object e) => _said("Unable to start the call. Please try again.", e)));
  void dropCall(CallEntry c) => MissedCallsService.instance.remove(c);

  /// The assistant says them, which marks them read; the refresh then
  /// takes the card away.
  Future<void> hearMessages() async {
    await AssistantEngine.instance.announceIncomingMessages();
    await BriefService.instance.refresh(force: true);
  }

  /// A request handed to the assistant, answered out loud — sending,
  /// calling or paying still asks for a yes, as any spoken request does.
  void ask(String request) => unawaited(AssistantEngine.instance
      .askAssistant(request)
      .catchError((Object e) => _said("Unable to submit the request. Please try again.", e)));
  void talk() => unawaited(AssistantEngine.instance
      .beginInlineConversation(name: AuthService.instance.user?.name)
      .catchError((Object e) => _said("Unable to start the conversation. Please try again.", e)));
  void hide(HomeCard c) => unawaited(HomeMemory.instance.hide(c.id));
  void open(BuildContext context, Widget page) => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => page));

  /// The meeting card's Prepare (2026-09-30): Meeting Prep for exactly
  /// that event.
  Future<void> prepareMeeting(BuildContext context, AgendaItem item) =>
      showMeetingPrep(context, meetingId: item.eventId);

  /// Where the spoken brief is (the Play button follows it).
  BriefPlayer get brief => BriefPlayer.instance;
}

/// ─────────────────────────────────────────────────────────────────────────
///  HOME'S FEED (2026-09-29): the Now card, up to two Also cards, three
///  lines of the day with the way into the calendar, and quick actions —
///  under the greeting ([leading]) and over the mic. Which cards, and why:
///  home_feed.dart. Loading shows the shape of the feed; offline shows the
///  saved day and says how old it is; nothing to do says so, calmly.
/// ─────────────────────────────────────────────────────────────────────────
class HomeFeedView extends StatefulWidget {
  const HomeFeedView({
    super.key,
    required this.leading,
    required this.padding,
    this.actions = const HomeActions(),
    this.clock = DateTime.now,
  });

  /// Scrolls as the first item: the greeting and the date.
  final Widget leading;
  final EdgeInsets padding;
  final HomeActions actions;

  /// Test seam for "in 25 min".
  final DateTime Function() clock;

  @override
  State<HomeFeedView> createState() => _HomeFeedViewState();
}

class _HomeFeedViewState extends State<HomeFeedView> {
  /// Cards whose button is waiting on the server.
  final _busy = <String>{};

  /// "In 25 min" stays true: the feed is worked out again every minute.
  Timer? _tick;

  HomeActions get _do => widget.actions;

  /// The movable sections, in the user's order (owner, 2026-11-21). Press
  /// and hold a card: a firm tap, the card lifts, and it is dragged to its
  /// new place on Home itself; the page scrolls while it is carried.
  Widget _sections() {
    return ValueListenableBuilder<List<String>>(
      valueListenable: HomeLayout.instance.order,
      builder: (context, order, _) {
        final ids = [for (final id in order) if (_section(id) != null) id];
        return SliverReorderableList(
          itemCount: ids.length,
          onReorderStart: (_) => HapticFeedback.heavyImpact(),
          onReorderEnd: (_) => HapticFeedback.mediumImpact(),
          onReorderItem: (from, to) {
            if (from == to) return;
            final next = List.of(ids);
            final id = next.removeAt(from);
            next.insert(to, id);
            HomeLayout.instance.set(next);
          },
          proxyDecorator: (child, _, anim) => AnimatedBuilder(
            animation: anim,
            builder: (context, c) {
              final t = Curves.easeOut.transform(anim.value);
              return Transform.scale(
                scale: 1 + 0.03 * t,
                child: Material(
                  color: Colors.transparent,
                  elevation: 14 * t,
                  shadowColor: Neon.violet.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(28),
                  child: c,
                ),
              );
            },
            child: child,
          ),
          itemBuilder: (context, i) {
            final id = ids[i];
            return ReorderableDelayedDragStartListener(
              key: ValueKey('home-section-$id'),
              index: i,
              child: Semantics(
                onLongPressHint: 'Move this card',
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 20),
                  child: Reveal(delayMs: 125 + 5 * i, child: _section(id)!),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget? _section(String id) => switch (id) {
        'assistant' => ValueListenableBuilder<String>(
            valueListenable: Persona.notifier,
            builder: (context, _, __) => _ownAssistant(_proKindOf(Persona.proKind)),
          ),
        'connect' => ConnectCard(onTap: () => _do.open(context, const AssistantsScreen())),
        'documents' => UploadFilesCard(onTap: () => _do.open(context, const DocumentsScreen())),
        'quick_tools' => QuickToolsSection(onOpen: (page) => _do.open(context, page)),
        'popular_apps' => PopularAppsSection(onOpen: (page) => _do.open(context, page)),
        'price_compare' => PriceCompareSection(onOpen: (page) => _do.open(context, page)),
        'payment_apps' => const PaymentApps(),
        'quick_apps' => const QuickApps(),
        _ => null,
      };

  /// The user's own assistant: their profession's, or their workspace.
  Widget _ownAssistant(ProKind? mine) => mine != null
      ? ProBanners(kinds: [mine], onOpen: (k) => _do.open(context, ProAssistantScreen(kind: k)))
      : Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: MyAssistantBanner(onOpen: () => _do.open(context, const WorkspaceScreen())),
        );

  @override
  void initState() {
    super.initState();
    unawaited(HomeLayout.instance.load());
    unawaited(HomeMemory.instance.load());
    unawaited(HomeNews.instance.load());
    // Play my day's words, fetched ahead so the tap speaks at once.
    unawaited(BriefPlayer.instance.prewarm());
    ShoppingService.instance.ensureLoaded();
    _tick = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!mounted) return;
      // The saved headlines are refreshed in the background (News warms
      // them at launch and on return); pick them up.
      unawaited(HomeNews.instance.load());
      setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final memory = HomeMemory.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([
        BriefService.instance,
        MissedCallsService.instance.pending,
        memory,
        HomeNews.instance,
        ShoppingService.instance,
        _do.brief,
      ]),
      builder: (context, _) {
        final svc = BriefService.instance;
        final now = widget.clock();
        final missed = MissedCallsService.instance.pending.value;
        final feed = HomeRanker.rank(
          brief: svc.brief,
          now: now,
          missed: missed,
          hidden: memory.hiddenAt(now),
          newUser: svc.loaded && memory.isNew(now),
        );
        // Not loaded and it failed: the error, unless missed calls still
        // make a feed worth showing (with a line saying the rest is not
        // there). Never "all clear" about a day that did not load.
        final state = svc.loaded
            ? 'loaded'
            : !svc.failed
                ? 'loading'
                : missed.isEmpty
                    ? 'failed'
                    : 'partial';
        // ALWAYS USEFUL: under what is personal, the context and discovery
        // cards that fit (home_extras.dart) — also when the day could not
        // load: the saved headlines and a tip need no connection.
        final personal = state == 'failed'
            ? 1 // the error card takes the Now card's place
            : (feed.now != null ? 1 : 0) + feed.also.length;
        final toBuy = [
          for (final i in ShoppingService.instance.items)
            if (!i.checked) i.name,
        ];
        // Tips ("Try asking") are gone from Home: they said what the one
        // suggestion row below says (client, 2026-11-01).
        final extras = state == 'loading'
            ? const <HomeExtra>[]
            : HomeExtras.pick(
                room: math.max(
                    0, HomeExtras.room(personal: personal, hasDay: feed.day.isNotEmpty)),
                now: now,
                toBuy: toBuy.length,
                toBuyNames: toBuy.take(3).toList(),
                news: HomeNews.instance.itemsWith(svc.brief.headlines),
                newsOn: memory.newsOn.value,
                hidden: memory.hiddenAt(now),
              ).where((e) => e.tip == null).toList();
        final p = widget.padding;
        return CustomScrollView(
          slivers: [
           SliverPadding(
            padding: EdgeInsets.fromLTRB(p.left, p.top, p.right, 0),
            sliver: SliverList.list(children: [
            // Kept alive: scrolled away and back, it must not replay its
            // entrance.
            _KeepAlive(child: widget.leading),
            const SizedBox(height: 20),
            // The first minute: what registration no longer asks (2026-12-02).
            const GetStartedCard(),
            // A cab booked by voice: driver, car, OTP, Cancel (2026-11-21).
            const RideStrip(),
            // Orders placed by voice: food, groceries, medicines, parcels.
            const OrderStrip(),
            StateSwitch(
              state: state,
              child: switch (state) {
                'failed' => NeonErrorState(
                    message: "Unable to load your day.",
                    onRetry: () => svc.refresh(force: true),
                  ),
                'loading' => const _Skeleton(),
                _ => _body(feed, svc.brief, now),
              },
            ),
            if (state == 'partial' || (state == 'loaded' && svc.stale))
              _status(svc),
            const SizedBox(height: 28),
            ]),
           ),
            // THE SECTIONS IN THE USER'S ORDER (owner, 2026-11-21): press
            // and hold a card and drag it, right here on Home.
           SliverPadding(
            padding: EdgeInsets.fromLTRB(p.left, 0, p.right, 0),
            sliver: _sections(),
           ),
           SliverPadding(
            padding: EdgeInsets.fromLTRB(p.left, 0, p.right, p.bottom),
            sliver: SliverList.list(children: [
            if (extras.isNotEmpty) ...[
              const SizedBox(height: 24),
              Reveal(
                delayMs: 140,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final e in extras)
                      KeyedSubtree(key: ValueKey(e.id), child: _extra(e, svc.brief)),
                  ],
                ),
              ),
            ],
            // Once per release: what just got better. Below the day, never
            // above what needs the user.
            const SizedBox(height: 20),
            const WhatsNewCard(),
            // JYOTISH (2026-11-22): the Vedic horoscope, last on Home.
            const SizedBox(height: 20),
            Reveal(
              delayMs: 180,
              child: JyotishCard(onOpen: (page) => _do.open(context, page)),
            ),
            ]),
           ),
          ],
        );
      },
    );
  }

  // ── the feed ─────────────────────────────────────────────────────────

  Widget _body(HomeFeed feed, TodayBrief b, DateTime clock) {
    // NO "GET STARTED" CARD (client, 2026-11-01: "remove unnecessary
    // elements"): "Ask me anything / Talk to me" repeated the mic in the
    // dock and the suggestion row below; an empty day shows nothing.
    final now = feed.now?.kind == HomeCardKind.getStarted ? null : feed.now;
    // LIGHT PREMIUM HOME (owner, 2026-11-02): the Next card, the day in
    // numbers, then ONE mixed feed — what else needs you, then the day.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        // A new Next card replaces the last one: it fades and rises in.
        // ONE COMPACT CARD (owner, 2026-11-04: "compress this and save
        // space"): all-clear and the day's numbers together when nothing
        // needs you; otherwise the Next card with a slim numbers row.
        // THE NEXT APPOINTMENT booked through a contact's assistant, first
        // thing on Home (owner, 2026-11-21).
        if (b.appointments.isNotEmpty) ...[
          Reveal(delayMs: 30, child: AppointmentStrip(appointments: b.appointments)),
          const SizedBox(height: 10),
        ],
        Reveal(
          delayMs: 40,
          child: StateSwitch(
            state: now?.id ?? 'clear',
            // NO "ALL CLEAR" (owner, 2026-12-18: "no necessity of showing
            // that"): nothing needs you → only the day's numbers, if any.
            child: now == null
                ? (_hasNumbers(b)
                    ? GlassCard(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: _numbers(b))
                    : const SizedBox.shrink())
                : now.kind == HomeCardKind.message
                    ? _messagesCard(now, b)
                    : _nowCard(now),
          ),
        ),
        if (now != null && _hasNumbers(b)) ...[
          const SizedBox(height: 10),
          Reveal(
              delayMs: 70,
              child: GlassCard(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: _numbers(b))),
        ],
        // "Later today", Play my day and "Nothing else on your list"
        // came out (owner, 2026-11-04); the day's own rows still show.
        if ((feed.also.isNotEmpty || feed.day.isNotEmpty) &&
            (now != null || _hasNumbers(b)))
          const SizedBox(height: 14),
        // Rows leaving or arriving: the space opens and closes, it does
        // not jump.
        AnimatedSize(
          duration: Motion.short,
          curve: Motion.easeMove,
          alignment: Alignment.topCenter,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < feed.also.length; i++)
                KeyedSubtree(
                    key: ValueKey(feed.also[i].id),
                    child: feed.also[i].kind == HomeCardKind.message
                        ? Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: _messagesCard(feed.also[i], b))
                        : _alsoRow(feed.also[i], homeRowColor(i))),
            ],
          ),
        ),
        if (feed.day.isNotEmpty)
          // The timeline's colours carry on after the rows' (no repeats).
          Reveal(delayMs: 120, child: _day(feed, offset: feed.also.length)),
      ],
    );
  }

  bool _hasNumbers(TodayBrief b) =>
      b.agenda.any((a) => a.kind == 'meeting' || a.kind == 'reminder');

  /// THE DAY IN NUMBERS: meetings and reminders today, counted from the
  /// brief, each opening its page. (Bills went with Finance, 2026-12-19.)
  Widget _numbers(TodayBrief b) {
    final meetings = b.agenda.where((a) => a.kind == 'meeting').length;
    final reminders = b.agenda.where((a) => a.kind == 'reminder').length;
    Widget cell(int n, String one, String many, Widget page) => Expanded(
          child: Tappable(
            onTap: () => _do.open(context, page),
            semanticLabel: '$n ${n == 1 ? one : many} today',
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: ExcludeSemantics(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text('$n',
                        style: NeonType.manrope(20, FontWeight.w800).copyWith(
                            color: n > 0 ? Neon.violet : Neon.textHi,
                            fontFeatures: NeonType.figures)),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(n == 1 ? one : many,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: NeonType.manrope(12.5, FontWeight.w600)
                              .copyWith(color: Neon.textLo)),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
    return Row(children: [
      cell(meetings, 'Meeting', 'Meetings', const CalendarScreen()),
      cell(reminders, 'Reminder', 'Reminders', const RemindersScreen()),
    ]);
  }

  static ProKind? _proKindOf(String? k) => switch (k) {
        'doctor' => ProKind.doctor,
        'advocate' => ProKind.advocate,
        'business' => ProKind.business,
        _ => null,
      };


  /// Every unread message in one compact card (messages_card.dart).
  Widget _messagesCard(HomeCard c, TodayBrief b) {
    final (_, notNow) = _buttons(c);
    return MessagesCard(
      messages: b.messages,
      onDismiss: notNow == null ? null : () => _run(c.id, notNow.run),
    );
  }

  Widget _nowCard(HomeCard c) {
    final (primary, secondary) = _buttons(c);
    final busy = _busy.contains(c.id);
    final open = _pageFor(c);
    const ink = Colors.white;
    return Semantics(
      container: true,
      label: _spoken(c),
      child: _Tap(
        onTap: open == null ? null : () => _do.open(context, open),
        // THE NEXT CARD (light premium, 2026-11-02): the one raised violet
        // thing on Home. Its violet is the deep fill white words pass on
        // (4.5:1) in both themes, lit a little from the top-left.
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Color.lerp(Neon.accentFill, Colors.white, 0.06)!,
                Color.lerp(Neon.accentFill, Colors.black, 0.18)!,
              ],
            ),
            borderRadius: BorderRadius.circular(Neon.rXl),
            border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
            boxShadow: Neon.halo(Neon.violet),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              ExcludeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            c.reason,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: NeonType.manrope(NeonType.callout, FontWeight.w600)
                                .copyWith(color: ink, fontFeatures: NeonType.figures),
                          ),
                        ),
                        const SizedBox(width: Neon.s2),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: ink.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(Neon.rPill),
                          ),
                          child: Text(_kindName(c.kind),
                              style: NeonType.manrope(NeonType.footnote, FontWeight.w700)
                                  .copyWith(color: ink)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      c.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: NeonType.manrope(19, FontWeight.w800)
                          .copyWith(color: ink, letterSpacing: -0.4, height: 1.2),
                    ),
                    if (c.detail != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        c.detail!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: ink.withValues(alpha: 0.9), fontSize: 13, height: 1.35),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (primary != null) _primary(c.id, primary, busy, onBrand: true),
                  if (secondary != null) _secondary(c.id, secondary, busy, onBrand: true),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _alsoRow(HomeCard c, Color color) {
    final (primary, secondary) = _buttons(c);
    final act = primary ?? secondary;
    final busy = _busy.contains(c.id);
    final open = _pageFor(c);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        container: true,
        label: _spoken(c),
        child: _Tap(
          onTap: open == null ? null : () => _do.open(context, open),
          // Its own colour (2026-11-22, Manish): a tinted card, a solid
          // icon tile and a Done in that colour.
          child: Container(
            constraints: const BoxConstraints(minHeight: 68),
            padding: const EdgeInsets.fromLTRB(Neon.s3, Neon.s2 + 2, Neon.s1, Neon.s2 + 2),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(Neon.rCard),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color.alphaBlend(color.withValues(alpha: Neon.isDark ? 0.24 : 0.14), Neon.surface),
                  Color.alphaBlend(color.withValues(alpha: Neon.isDark ? 0.06 : 0.04), Neon.surface),
                ],
              ),
              border: Border.all(color: color.withValues(alpha: 0.45), width: 1.2),
              boxShadow: [BoxShadow(color: color.withValues(alpha: 0.18), blurRadius: 16, offset: const Offset(0, 6))],
            ),
            child: Row(
              children: [
                ExcludeSemantics(
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(Neon.rTile),
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [color, Color.lerp(color, Colors.black, 0.25)!],
                      ),
                      boxShadow: [BoxShadow(color: color.withValues(alpha: 0.4), blurRadius: 10)],
                    ),
                    child: Icon(_look(c.kind).$1, color: Colors.white, size: 21),
                  ),
                ),
                const SizedBox(width: Neon.s3),
                Expanded(
                  child: ExcludeSemantics(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          c.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: NeonType.manrope(NeonType.body, FontWeight.w600)
                              .copyWith(color: Neon.textHi),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          [c.reason, if (c.detail != null) c.detail!].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: Neon.textLo, fontSize: NeonType.footnote,
                              fontFeatures: NeonType.figures),
                        ),
                      ],
                    ),
                  ),
                ),
                if (act != null) _coloured(c.id, act, busy, color),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// THE DAY AS A TIMELINE (redesign, 2026-11-01): times down the left, a
  /// rail with a dot per thing. Its heading is "Later today" above the
  /// mixed feed; the month is in the Meetings number and Hub → Calendar.
  Widget _day(HomeFeed feed, {int offset = 0}) {
    return GlassCard(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
      child: Column(
        children: [
          for (var i = 0; i < feed.day.length; i++)
            _line(feed.day[i],
                first: i == 0, last: i == feed.day.length - 1, color: homeRowColor(offset + i)),
        ],
      ),
    );
  }

  Widget _line(HomeLine l, {bool first = false, bool last = false, Color? color}) {
    final page = l.item.kind == 'reminder'
        ? const RemindersScreen()
        : const CalendarScreen();
    return TimelineRow(
      time: l.time,
      title: l.item.title,
      icon: l.item.kind == 'reminder' ? Icons.notifications_none_rounded : Icons.event_outlined,
      first: first,
      last: last,
      color: color,
      onTap: () => _do.open(context, page),
    );
  }


  Widget _status(BriefService svc) {
    final at = svc.updatedAt;
    final text = !svc.loaded
        ? "Unable to load your day."
        : at == null
            ? 'Offline · showing your last saved briefing'
            : 'Offline · updated ${CallHistory.clock(at)}';
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Icon(Icons.cloud_off_rounded, size: 16, color: Neon.textLo),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text,
                style: TextStyle(color: Neon.textLo, fontSize: NeonType.footnote)),
          ),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: Neon.violet,
              minimumSize: const Size(48, 48),
            ),
            onPressed: () => svc.refresh(force: true),
            child: const Text('Retry'),
          ),
        ],
      ),
    );
  }

  // ── always useful: context and discovery ─────────────────────────────

  Widget _extra(HomeExtra e, TodayBrief b) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: switch (e.kind) {
          HomeExtraKind.weather => _weather(e.weather!, b),
          HomeExtraKind.shopping => _shopping(e),
          HomeExtraKind.news => _news(e.news),
          HomeExtraKind.tip => _tip(e),
        },
      );

  /// A context row: the Also card's shape, with what it is as the second
  /// line.
  Widget _contextRow({
    required String id,
    required NeonTone tone,
    required IconData icon,
    required Color tint,
    required String title,
    required String subtitle,
    _Act? act,
    VoidCallback? onTap,
  }) {
    final busy = _busy.contains(id);
    return Semantics(
      container: true,
      label: '$subtitle: $title',
      child: _Tap(
        onTap: onTap,
        child: GlassCard(
          minHeight: 68,
          padding: const EdgeInsets.fromLTRB(Neon.s3, Neon.s2 + 2, Neon.s1, Neon.s2 + 2),
          child: Row(
            children: [
              ExcludeSemantics(child: _iconTile(icon, tint, 40)),
              const SizedBox(width: Neon.s3),
              Expanded(
                child: ExcludeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: NeonType.manrope(NeonType.body, FontWeight.w600)
                              .copyWith(color: Neon.textHi)),
                      const SizedBox(height: 2),
                      Text(subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              color: Neon.textLo, fontSize: NeonType.footnote)),
                    ],
                  ),
                ),
              ),
              if (act != null) _compact(id, act, busy, tone: tone) else const SizedBox(width: Neon.s3),
            ],
          ),
        ),
      ),
    );
  }

  Widget _weather(WeatherNote w, TodayBrief b) {
    final (icon, tint) = switch (w.kind) {
      'rain' => (Icons.umbrella_rounded, Neon.accentC),
      'heat' => (Icons.thermostat_rounded, Neon.accentD),
      _ => (Icons.wb_sunny_rounded, Neon.accentD),
    };
    final from = w.from;
    return _contextRow(
      id: 'weather',
      tone: NeonTone.info,
      icon: icon,
      tint: tint,
      title: w.text,
      subtitle: 'Weather',
      // Rain on its way is worth a reminder; heat and sun are just told.
      act: w.kind == 'rain' && from != null
          ? _Act('Set Reminder', Icons.alarm_add_rounded, () async {
              _do.ask('Set a reminder to carry an umbrella half an hour before '
                  '${_hour(from)} today.');
              return true;
            })
          : null,
    );
  }

  Widget _shopping(HomeExtra e) => _contextRow(
        id: 'shopping',
        tone: NeonTone.action,
        icon: Icons.shopping_basket_rounded,
        tint: Neon.accentE,
        title: e.toBuy == 1 ? '1 item to buy' : '${e.toBuy} items to buy',
        subtitle: 'Shopping List · ${e.toBuyNames.join(', ')}',
        onTap: () => _do.open(context, const ShoppingListScreen()),
        act: _Act('Open', Icons.chevron_right_rounded, () async {
          _do.open(context, const ShoppingListScreen());
          return true;
        }),
      );

  /// Two headlines, marked as the news they are — not the assistant's own
  /// words — with where they come from. A tap reads the story; the ✕
  /// takes news off Home (You → Home puts it back).
  Widget _news(List<NewsItem> items) {
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(Neon.s4, Neon.s1, Neon.s1, Neon.s1),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.newspaper_rounded, size: 16, color: Neon.textLo),
              const SizedBox(width: 8),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text('In the News',
                      style: NeonType.eyebrow.copyWith(color: Neon.textLo)),
                ),
              ),
              IconButton(
                tooltip: 'Hide News on Home',
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                onPressed: _hideNews,
                icon: Icon(Icons.close_rounded, size: 18, color: Neon.textLo),
              ),
            ],
          ),
          for (final n in items)
            Semantics(
              button: true,
              label: '${n.title}. From ${n.source}',
              excludeSemantics: true,
              child: InkWell(
                borderRadius: BorderRadius.circular(Neon.rSm),
                onTap: () => _do.open(context, NewsStoryScreen(item: n)),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(0, 6, 10, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(n.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: NeonType.manrope(NeonType.body, FontWeight.w600)
                              .copyWith(color: Neon.textHi, height: 1.3)),
                      const SizedBox(height: 2),
                      Text(
                        [if (n.source.isNotEmpty) n.source, if (n.age.isNotEmpty) n.age]
                            .join(' · '),
                        style: TextStyle(
                            color: Neon.textLo, fontSize: NeonType.footnote),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              style: TextButton.styleFrom(
                foregroundColor: Neon.violet,
                minimumSize: const Size(48, 48),
                textStyle: NeonType.manrope(NeonType.footnote, FontWeight.w700),
              ),
              onPressed: () => _do.open(context, const NewsScreen()),
              child: const Text('More News'),
            ),
          ),
        ],
      ),
    );
  }

  void _hideNews() {
    HapticFeedback.selectionClick();
    unawaited(HomeMemory.instance.setNewsOn(false));
    unawaited(AppFeedback.showUndo(context, 'News hidden from Home.',
        onUndo: () => unawaited(HomeMemory.instance.setNewsOn(true))));
  }

  /// One real thing to try: a question runs with a tap; an action opens
  /// the mic for the user's own words.
  Widget _tip(HomeExtra e) {
    final t = e.tip!;
    final busy = _busy.contains(e.id);
    final ask = t.ask;
    final primary = ask != null
        ? _Act('Try It', Icons.graphic_eq_rounded, () async {
            _do.ask(ask);
            return true;
          })
        : _Act('Speak Now', Icons.mic_rounded, () async {
            _do.talk();
            return true;
          });
    final later = _Act('Not Now', null, () async {
      unawaited(HomeMemory.instance.hide(e.id));
      return true;
    });
    return Semantics(
      container: true,
      label: 'Suggested request: ${t.say}. ${t.why}',
      child: GlassCard(
        padding: const EdgeInsets.fromLTRB(Neon.s4, Neon.s4, Neon.s2, Neon.s1 + 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExcludeSemantics(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.auto_awesome_rounded, size: 16, color: Neon.violet),
                      const SizedBox(width: 8),
                      Text('Suggested Request',
                          style: NeonType.eyebrow.copyWith(color: Neon.textLo)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text('“${t.say}”',
                      style: NeonType.manrope(NeonType.rowTitle, FontWeight.w600)
                          .copyWith(color: Neon.textHi)),
                  const SizedBox(height: 2),
                  Text(t.why,
                      style: TextStyle(color: Neon.textLo, fontSize: NeonType.footnote)),
                ],
              ),
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _compact(e.id, primary, busy, tone: NeonTone.tip),
                _secondary(e.id, later, busy),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// "5 pm" from "17:00".
  static String _hour(String hhmm) {
    final n = (int.tryParse(hhmm.split(':').first) ?? 0) % 24;
    return '${n % 12 == 0 ? 12 : n % 12} ${n < 12 ? 'am' : 'pm'}';
  }

  /// A quiet tonal tile (premium pass): the kind in its colour, softly.
  static Widget _iconTile(IconData icon, Color tint, double size) =>
      GlassTile(icon, tint, size: size);

  // ── buttons ──────────────────────────────────────────────────────────

  (_Act?, _Act?) _buttons(HomeCard c) {
    final notNow = _Act('Not Now', null, () async {
      _do.hide(c);
      return true;
    });
    switch (c.kind) {
      case HomeCardKind.meeting:
        // PREPARE (2026-09-30): Meeting Prep for this event — who is in
        // it, last time, promises, talking points — instead of a spoken
        // question.
        return (
          _Act('Prepare', Icons.groups_rounded, () async {
            unawaited(_do
                .prepareMeeting(context, c.item!)
                .catchError((Object e) => _said("Unable to open meeting preparation.", e)));
            return true;
          }),
          notNow,
        );
      case HomeCardKind.reminder:
        // Without an id there is nothing on the server to change.
        if (c.item?.id == null) return (null, notNow);
        return (
          _Act('Done', Icons.check_rounded, () => _done(c)),
          _Act('Later', Icons.schedule_rounded, () => _later(c)),
        );
      case HomeCardKind.promise:
        return (_Act('Done', Icons.check_rounded, () => _done(c)), notNow);
      case HomeCardKind.missedCall:
        final call = c.call!;
        return (
          call.dialable.isEmpty
              ? null
              : _Act('Call Back', Icons.call_rounded, () async {
                  _do.callBack(call);
                  return true;
                }),
          _Act('Not Now', null, () async {
            _do.dropCall(call);
            return true;
          }),
        );
      case HomeCardKind.message:
        return (
          _Act('Listen', Icons.volume_up_rounded, () async {
            await _do.hearMessages();
            return true;
          }),
          notNow,
        );
      case HomeCardKind.birthday:
        final who = c.person ?? c.title;
        return (
          _Act('Send Wishes', Icons.celebration_rounded, () async {
            _do.ask('Help me wish $who: it is ${c.title} '
                '${c.reason.toLowerCase()}. Draft a warm message and ask me '
                'before sending it.');
            return true;
          }),
          notNow,
        );
      case HomeCardKind.getStarted:
        return (
          _Act('Speak Now', Icons.mic_rounded, () async {
            _do.talk();
            return true;
          }),
          notNow,
        );
    }
  }

  Future<bool> _done(HomeCard c) async {
    final ok = c.promise != null
        ? await _do.completePromise(c.promise!)
        : await _do.completeReminder(c.item!);
    if (!ok) _failed("Unable to mark as completed.", () => _run(c.id, () => _done(c)));
    return ok;
  }

  /// An hour after it was due (or from now, if that has passed), on the
  /// next five minutes.
  Future<bool> _later(HomeCard c) async {
    final now = widget.clock();
    final from = c.at != null && c.at!.isAfter(now) ? c.at! : now;
    final raw = from.add(const Duration(hours: 1));
    final to = DateTime(raw.year, raw.month, raw.day, raw.hour,
        (raw.minute / 5).ceil() * 5);
    final ok = await _do.moveReminder(c.item!, to);
    if (!mounted) return ok;
    if (ok) {
      AppFeedback.show('Rescheduled to ${CallHistory.clock(to)}.',
          context: context, tone: FeedbackTone.success);
    } else {
      _failed("Unable to reschedule the reminder.", () => _run(c.id, () => _later(c)));
    }
    return ok;
  }

  void _failed(String what, VoidCallback retry) {
    if (!mounted) return;
    AppFeedback.showRetry('$what Check your internet connection.',
        context: context, onRetry: retry);
  }

  /// Runs a button. Only one request per card at a time; the button shows
  /// it is working until the server answers.
  Future<void> _run(String id, Future<bool> Function() act) async {
    if (_busy.contains(id)) return;
    // The touch is answered now (owner, 2026-09-30: "buttons are laggy"):
    // the tick and the card's change come first, the server after.
    HapticFeedback.lightImpact();
    setState(() => _busy.add(id));
    try {
      await act();
    } catch (e) {
      AppLog.add('home', 'button on $id failed: $e');
      _failed("Unable to complete the action.",() => _run(id, act));
    }
    if (!mounted) return;
    setState(() => _busy.remove(id));
  }

  /// [onBrand]: on the violet Next card — a white pill with violet words.
  Widget _primary(String id, _Act a, bool busy, {bool onBrand = false}) {
    final bg = onBrand ? Colors.white : Neon.accentFill;
    final fg = onBrand ? Neon.accentFill : Neon.onAccent;
    return FilledButton.icon(
      onPressed: busy ? null : () => _run(id, a.run),
      icon: busy
          ? const NeonLoader.inline(size: 16, semanticLabel: 'In progress')
          : Icon(a.icon ?? Icons.arrow_forward_rounded, size: 18),
      label: Text(a.label),
      style: FilledButton.styleFrom(
        backgroundBuilder: onBrand ? ownFill : null,
        backgroundColor: bg,
        foregroundColor: fg,
        disabledBackgroundColor: bg.withValues(alpha: 0.6),
        disabledForegroundColor: fg,
        minimumSize: const Size(48, 40),
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        shape: const StadiumBorder(),
        textStyle: NeonType.manrope(14, FontWeight.w800),
      ),
    );
  }

  /// [onBrand]: on the violet Next card — white words on a white wash.
  Widget _secondary(String id, _Act a, bool busy, {bool onBrand = false}) =>
      TextButton(
        onPressed: busy ? null : () => _run(id, a.run),
        style: TextButton.styleFrom(
          foregroundColor: onBrand ? Colors.white : Neon.textHi,
          backgroundColor: onBrand ? Colors.white.withValues(alpha: 0.16) : null,
          minimumSize: const Size(48, 40),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          shape: const StadiumBorder(),
          textStyle: NeonType.manrope(14, FontWeight.w700),
        ),
        child: Text(a.label),
      );

  Widget _compact(String id, _Act a, bool busy, {NeonTone tone = NeonTone.brand}) =>
      Padding(
        padding: const EdgeInsets.only(right: 6),
        child: NeonPill(
          label: a.label,
          icon: a.icon,
          tone: tone,
          busy: busy,
          quiet: true,
          onPressed: () => _run(id, a.run),
        ),
      );

  /// A row's button in the row's own colour.
  Widget _coloured(String id, _Act a, bool busy, Color color) => Padding(
        padding: const EdgeInsets.only(right: 6),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(Neon.rPill),
            onTap: busy ? null : () => _run(id, a.run),
            child: Ink(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(Neon.rPill),
                color: color.withValues(alpha: Neon.isDark ? 0.22 : 0.14),
                border: Border.all(color: color.withValues(alpha: 0.7), width: 1.2),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (busy)
                    const NeonLoader.inline(size: 14, semanticLabel: 'In progress')
                  else if (a.icon != null)
                    Icon(a.icon, size: 16, color: Neon.isDark ? Color.lerp(color, Colors.white, 0.35) : color),
                  const SizedBox(width: 6),
                  Text(a.label,
                      style: NeonType.manrope(NeonType.footnote + 1, FontWeight.w800)
                          .copyWith(color: Neon.isDark ? Color.lerp(color, Colors.white, 0.35) : color)),
                ],
              ),
            ),
          ),
        ),
      );

  // ── looks and words ──────────────────────────────────────────────────

  Widget? _pageFor(HomeCard c) => switch (c.kind) {
        HomeCardKind.reminder => const RemindersScreen(),
        HomeCardKind.meeting ||
        HomeCardKind.promise ||
        HomeCardKind.birthday =>
          const CalendarScreen(),
        _ => null,
      };

  static String _spoken(HomeCard c) =>
      '${_kindName(c.kind)}: ${c.title}. ${c.reason}'
      '${c.detail == null ? '' : '. ${c.detail}'}';

  static String _kindName(HomeCardKind k) => switch (k) {
        HomeCardKind.meeting => 'Meeting',
        HomeCardKind.reminder => 'Reminder',
        HomeCardKind.promise => 'Commitment',
        HomeCardKind.missedCall => 'Missed Call',
        HomeCardKind.message => 'Message',
        HomeCardKind.birthday => 'Birthday',
        HomeCardKind.getStarted => 'Get Started',
      };

  static (IconData, Color) _look(HomeCardKind k) => switch (k) {
        HomeCardKind.meeting => (Icons.groups_rounded, Neon.accentA),
        HomeCardKind.reminder =>
          (Icons.notifications_active_rounded, Neon.accentA),
        HomeCardKind.promise => (Icons.handshake_rounded, Neon.accentB),
        HomeCardKind.missedCall => (Icons.phone_missed_rounded, Neon.accentB),
        HomeCardKind.message => (Icons.mark_email_unread_rounded, Neon.accentC),
        HomeCardKind.birthday => (Icons.cake_rounded, Neon.accentB),
        HomeCardKind.getStarted => (Icons.graphic_eq_rounded, Neon.accentA),
      };

}

/// A button: what it says, its icon, and what it does (true when done).
class _Act {
  _Act(this.label, this.icon, this.run);
  final String label;
  final IconData? icon;
  final Future<bool> Function() run;
}

/// A card that opens its page when tapped (the buttons on it win their
/// own taps). Dips a little under the finger, like every tappable surface.
class _Tap extends StatelessWidget {
  const _Tap({required this.onTap, required this.child});
  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (onTap == null) return child;
    return Semantics(
      onTapHint: 'open',
      child: PressScale(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: child,
        ),
      ),
    );
  }
}

/// The shape of the feed — the Now card and three lines — breathing gently
/// while the first brief loads. Still under reduced motion.
class _Skeleton extends StatefulWidget {
  const _Skeleton();

  @override
  State<_Skeleton> createState() => _SkeletonState();
}

class _SkeletonState extends State<_Skeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 900));
  late final Animation<double> _breath =
      Tween(begin: 0.45, end: 1.0).animate(_pulse);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Motion.reduced(context)) {
      _pulse
        ..stop()
        ..value = 1.0;
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  Widget _bar(double widthFactor, double height) => FractionallySizedBox(
        alignment: Alignment.centerLeft,
        widthFactor: widthFactor,
        child: Container(
          height: height,
          decoration: BoxDecoration(
            color: Neon.textDim.withValues(alpha: 0.35),
            borderRadius: BorderRadius.circular(6),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Loading your day',
      child: RepaintBoundary(
        child: FadeTransition(
          opacity: _breath,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Neon.surface,
                  borderRadius: BorderRadius.circular(Neon.rCard),
                  border: Border.all(color: Neon.hairline),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _bar(0.3, 14),
                    const SizedBox(height: 14),
                    _bar(0.8, 16),
                    const SizedBox(height: 8),
                    _bar(0.5, 12),
                    const SizedBox(height: 16),
                    _bar(0.35, 36),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              _bar(0.25, 14),
              for (final w in const [0.7, 0.55, 0.6]) ...[
                const SizedBox(height: 16),
                _bar(w, 12),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _KeepAlive extends StatefulWidget {
  const _KeepAlive({required this.child});
  final Widget child;

  @override
  State<_KeepAlive> createState() => _KeepAliveState();
}

class _KeepAliveState extends State<_KeepAlive>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

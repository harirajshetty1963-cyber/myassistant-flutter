import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/store_build.dart';
import '../../design/apple_kit.dart';
import '../../design/neon_tokens.dart';
import '../../design/neon_widgets.dart';
import '../../services/api_service.dart';
import '../../services/app_feedback.dart';
import '../../widgets/neon_cards.dart';
import '../premium/premium_screen.dart';
import '../share/poster_share.dart';
import 'wallet_service.dart';
import '../../services/auth_service.dart';
import '../../screens/auth/phone_verify_screen.dart';
import '../../services/avatar_message_service.dart';
import 'play_billing.dart';

/// A tapped "plan ending" or "running low" notice (server kind "wallet",
/// 2026-12-12) opens the Wallet, once the app has a signed-in screen to
/// push it onto.
abstract final class WalletNav {
  static const payload = 'wallet';

  static Future<void> open() async {
    for (var i = 0; i < 24; i++) {
      final nav = AvatarMessageService.navigatorKey.currentState;
      if (nav != null && AuthService.instance.user != null) {
        unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => const WalletEntry())));
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
  }
}

/// THE WAY IN: the Wallet when the server has one, else the plans screen
/// that was there before (an older server, or the wallet switched off).
class WalletEntry extends StatefulWidget {
  const WalletEntry({super.key, this.service});
  final WalletService? service;

  @override
  State<WalletEntry> createState() => _WalletEntryState();
}

class _WalletEntryState extends State<WalletEntry> {
  WalletService get _service => widget.service ?? WalletService.instance;
  late final Future<WalletSummary?> _first = _service.load();

  @override
  Widget build(BuildContext context) => FutureBuilder<WalletSummary?>(
        future: _first,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return NeonScaffold(
              appBar: appleAppBar(context, 'Wallet'),
              body: const Center(child: NeonLoader.inline(size: 28, semanticLabel: 'Loading')),
            );
          }
          final s = snap.data;
          if (s != null && s.enabled) return WalletScreen(service: _service, initial: s);
          // No answer (offline, a server hiccup) is not "no wallet": the
          // Wallet says so and offers Try Again (2026-12-14).
          if (s == null) return WalletScreen(service: _service);
          return const PremiumScreen();
        },
      );
}

/// ─────────────────────────────────────────────────────────────────────────
///  WALLET (owner, 2026-11-28). What the user has, what things cost, and
///  how to get more: a plan for the month, or a pack of credits.
/// ─────────────────────────────────────────────────────────────────────────
class WalletScreen extends StatefulWidget {
  const WalletScreen(
      {super.key,
      this.service,
      this.initial,
      this.openUrl,
      this.share,
      this.whatsApp,
      this.readClipboard,
      this.verifyNumber,
      this.playBuild = kPlayStoreBuild});
  final WalletService? service;
  final WalletSummary? initial;

  /// Test seam: opens the payment page.
  final Future<bool> Function(String url)? openUrl;

  /// Test seam: hands the invite text to the share sheet.
  final Future<void> Function(String text)? share;

  /// Test seam: the one-tap WhatsApp share (defaults to PosterShare.instance).
  final PosterShare? whatsApp;

  /// Test seam: what is on the clipboard (a friend's invite pasted there).
  final Future<String?> Function()? readClipboard;

  /// Test seam: opens number verification (defaults to [PhoneVerifyScreen]
  /// as a page of its own).
  final Future<void> Function(BuildContext context)? verifyNumber;

  /// A Google Play build may not sell credits through our own payment page.
  final bool playBuild;

  @override
  State<WalletScreen> createState() => _WalletScreenState();
}

class _WalletScreenState extends State<WalletScreen> with WidgetsBindingObserver {
  WalletService get _service => widget.service ?? WalletService.instance;
  late WalletSummary? _s = widget.initial;
  bool _failed = false;
  String? _buying;
  bool _awaitingPayment = false;

  /// A payment being confirmed after its page closed.
  bool _confirming = false;

  /// The two folded lists.
  bool _prices = true; // what things cost, shown open (2026-12-21)
  bool _allActivity = false;
  bool _allPayments = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (_s == null) _load();
    if (widget.playBuild) {
      // Also picks up a purchase left unconfirmed last time (PlayBilling).
      PlayBilling.instance.onCredited = () {
        if (mounted) _load();
      };
      _recoverPlay();
    }
  }

  /// Paid on Google Play but never credited (the app closed, no network, a
  /// UPI payment that completed later): ask Play for it.
  void _recoverPlay() {
    PlayBilling.instance.listen();
    final uid = AuthService.instance.user?.id;
    if (uid != null) unawaited(PlayBilling.instance.recover(userId: uid));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Back from the payment page: the credits arrive when the payment is
  /// confirmed to the server, so look again.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && widget.playBuild) _recoverPlay();
    if (state == AppLifecycleState.resumed && _awaitingPayment) {
      _awaitingPayment = false;
      unawaited(_confirm());
    }
  }

  /// Follows the payment just made until the server has its answer, and
  /// says how it went (2026-12-14). Without an order id (an older server)
  /// the wallet is simply loaded again.
  Future<void> _confirm({int tries = 12, Duration every = const Duration(seconds: 5)}) async {
    final id = _service.pendingOrder;
    if (id == null) return _load();
    setState(() => _confirming = true);
    final o = await _service.follow(id, tries: tries, every: every);
    if (!mounted) return;
    setState(() => _confirming = false);
    await _load();
    if (!mounted) return;
    if (o != null && o.paid) {
      AppFeedback.show('Payment received. ${o.name} has been added to your wallet.', context: context);
    } else if (o != null && o.closed) {
      AppFeedback.show('The payment was not completed. You have not been charged.', context: context);
    } else {
      AppFeedback.show(
          'Your payment has not been confirmed yet. If you paid, your credits will appear shortly and you will receive a notification.',
          context: context);
    }
  }

  @visibleForTesting
  Future<void> confirmForTest({int tries = 1, Duration every = Duration.zero}) => _confirm(tries: tries, every: every);

  Future<void> _load() async {
    final s = await _service.load();
    if (!mounted) return;
    setState(() {
      _failed = s == null && _s == null;
      if (s != null) _s = s;
    });
  }

  Future<void> _buy(String sku, String label) async {
    if (_buying != null) return;
    HapticFeedback.selectionClick();
    if (widget.playBuild) return _buyOnPlay(sku, label);
    setState(() => _buying = sku);
    final r = await _service.buy(sku);
    if (!mounted) return;
    setState(() => _buying = null);
    if (r.url == null) {
      AppFeedback.show(r.message ?? 'The recharge could not be started. Please try again.',
          context: context, tone: FeedbackTone.error);
      return;
    }
    final open = widget.openUrl ?? (u) => launchUrl(Uri.parse(u), mode: LaunchMode.externalApplication);
    final ok = await open(r.url!);
    if (!mounted) return;
    if (ok) {
      _awaitingPayment = true;
      AppFeedback.show('Complete the payment for $label. Your credits appear here as soon as it is confirmed.',
          context: context);
    } else {
      AppFeedback.show('Unable to open the payment page. Please try again.',
          context: context, tone: FeedbackTone.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _s;
    return NeonScaffold(
      appBar: appleAppBar(context, 'Wallet'),
      body: s == null
          ? (_failed
              ? NeonErrorState(
                  message: 'Unable to Load Your Wallet',
                  onRetry: () {
                    setState(() => _failed = false);
                    _load();
                  })
              : const Center(child: NeonLoader.inline(size: 28, semanticLabel: 'Loading')))
          : RefreshIndicator(onRefresh: _load, child: _body(s)),
    );
  }

  /// The Play build: Google Play takes the payment, our server adds it.
  Future<void> _buyOnPlay(String sku, String label) async {
    final uid = AuthService.instance.user?.id;
    if (uid == null) return;
    if (uid <= 0) {
      // Offline since launch: a payment now could not be matched to them.
      AppFeedback.show('Your account could not be confirmed. Check your internet connection and reopen the app.',
          context: context, tone: FeedbackTone.error);
      return;
    }
    setState(() => _buying = sku);
    final message = await PlayBilling.instance.buy(sku, userId: uid);
    if (!mounted) return;
    setState(() => _buying = null);
    if (message == null) {
      AppFeedback.show('$label is now in your wallet.', context: context);
      _load();
    } else {
      AppFeedback.show(message, context: context);
    }
  }

  /// THE PAGE, IN ORDER OF WHAT PEOPLE COME FOR (redesign, owner
  /// 2026-12-02: "overcrowded ... redesign that billing UI much more
  /// clearly"): what I have; how to get more (ONE of plans or packs on
  /// screen at a time); invite; and the reference lists folded away.
  Widget _body(WalletSummary s) {
    // The Play build sells through Google Play once this server can confirm
    // Play purchases; the other builds through the payment page.
    final sell = widget.playBuild ? s.playBilling : s.canBuy;
    final shown = _allActivity ? s.activity.take(30).toList() : s.activity.take(4).toList();
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(16, 8, 16, 28 + MediaQuery.paddingOf(context).bottom),
      children: [
        if (_confirming)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: GlassCard(
              child: Row(children: [
                const NeonLoader.inline(size: 20, semanticLabel: 'Confirming'),
                const SizedBox(width: 12),
                Expanded(
                  child: Text('Confirming your payment…',
                      style: NeonType.manrope(15, FontWeight.w700).copyWith(color: Neon.textHi)),
                ),
              ]),
            ),
          ),
        _balance(s),
        if (s.low && !s.unlimited) _lowCard(s, sell),
        // THREE TIERS ONLY (owner, 2026-12-21): no monthly plans, no trial,
        // no invite or streak gifts on this page. One balance, recharged
        // with the button on the balance card.
        if (!s.unlimited && !sell)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
                widget.playBuild
                    ? 'Recharges will be available here through Google Play.'
                    : 'Recharge is coming soon. Until then, replies keep coming when credits run out, '
                        "in your phone's own voice.",
                style: TextStyle(color: Neon.textLo, fontSize: 13, height: 1.4)),
          ),
        const SizedBox(height: 22),
        if (_priceRows(s.prices).isNotEmpty) GroupedCard(children: [
          AppleRow(
            title: 'What Things Cost',
            subtitle: _prices ? null : 'Credits for a reply, a minute of voice, a picture',
            trailing: Icon(_prices ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: Neon.textLo),
            onTap: () => setState(() => _prices = !_prices),
          ),
          if (_prices)
            for (final e in _priceRows(s.prices))
              AppleRow(
                title: e.$1,
                subtitle: e.$2,
                trailing: Text('${WalletService.count(e.$3)} credits',
                    style: NeonType.manrope(14, FontWeight.w700).copyWith(color: Neon.textHi)),
              ),
        ]),
        if (s.activity.isNotEmpty) ...[
          const GroupLabel('Recent Activity'),
          GroupedCard(children: [
            for (final a in shown)
              AppleRow(
                title: a.what.isEmpty ? (a.credits >= 0 ? 'Credits added' : 'Credits used') : a.what,
                subtitle: a.at == null ? null : _date(a.at!),
                trailing: Text('${a.credits > 0 ? '+' : ''}${WalletService.count(a.credits)}',
                    style: NeonType.manrope(14, FontWeight.w700)
                        .copyWith(color: a.credits > 0 ? Neon.successInk : Neon.textHi)),
              ),
            if (s.activity.length > 4)
              AppleRow(
                title: _allActivity ? 'Show Less' : 'Show All',
                titleColor: Neon.violet,
                onTap: () => setState(() => _allActivity = !_allActivity),
              ),
          ]),
        ],
        if (s.orders.isNotEmpty) ...[
          const GroupLabel('Payments'),
          GroupedCard(children: [
            for (final o in s.orders.take(_allPayments ? 10 : 3))
              AppleRow(
                title: o.name.isEmpty ? 'Recharge' : o.name,
                subtitle: [
                  if (o.at != null) _date(o.at!),
                  o.statusLabel,
                  if (o.via.isNotEmpty && o.paid) o.via,
                ].join(' · '),
                trailing: Text(WalletService.rupees(o.amountPaise),
                    style: NeonType.manrope(14, FontWeight.w700)
                        .copyWith(color: o.closed ? Neon.textLo : Neon.textHi)),
              ),
            if (s.orders.length > 3)
              AppleRow(
                title: _allPayments ? 'Show Less' : 'Show All',
                titleColor: Neon.violet,
                onTap: () => setState(() => _allPayments = !_allPayments),
              ),
          ]),
          const SizedBox(height: 6),
          Text(
              widget.playBuild
                  ? 'Google Play emails a receipt for every payment made in this app.'
                  : 'Razorpay emails a receipt for every payment to the address of your account.',
              style: TextStyle(color: Neon.textLo, fontSize: 12, height: 1.4)),
        ],
        const SizedBox(height: 14),
        Wrap(spacing: 4, children: [
          // The website's price list is for payments made outside Google
          // Play; Play does not allow its app to lead there.
          if (!widget.playBuild)
            TextButton(onPressed: () => _openPage('/legal/pricing'), child: const Text('Pricing')),
          TextButton(onPressed: () => _openPage('/legal/refunds'), child: const Text('Refunds and Cancellations')),
        ]),
        const SizedBox(height: 4),
        Text(
            s.unlimited
                ? 'Your account is unlimited: nothing is ever taken from it.'
                : 'Each use takes its credits from your balance. When it runs out, replies keep coming '
                    "in your phone's own voice; pictures and AI calls need a recharge.",
            style: TextStyle(color: Neon.textDim, fontSize: 12, height: 1.45)),
      ],
    );
  }

  Future<void> _openPage(String path) async {
    final ok = await launchUrl(Uri.parse('${ApiService.baseUrl}$path'), mode: LaunchMode.externalApplication)
        .catchError((_) => false);
    if (!ok && mounted) {
      AppFeedback.show('Unable to open the page. Please try again.', context: context, tone: FeedbackTone.error);
    }
  }

  Widget _lowCard(WalletSummary s, bool sell) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: GlassCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('You Are Running Low', style: NeonType.manrope(16, FontWeight.w700).copyWith(color: Neon.textHi)),
            const SizedBox(height: 4),
            Text(
                sell
                    ? 'Recharge to keep the HD voice, pictures and AI calls going.'
                    : "Replies keep coming when credits run out, in your phone's own voice.",
                style: TextStyle(color: Neon.textLo, fontSize: 13, height: 1.4)),
          ]),
        ),
      );

  Widget _balance(WalletSummary s) => GlassCard(
        glow: Neon.violet,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('CREDITS', style: NeonType.eyebrow.copyWith(color: Neon.textLo)),
          const SizedBox(height: 4),
          Semantics(
            label: s.unlimited ? 'Unlimited credits' : '${WalletService.count(s.total)} credits',
            excludeSemantics: true,
            child: Text(s.unlimited ? 'Unlimited' : WalletService.count(s.total),
                style: NeonType.manrope(40, FontWeight.w800).copyWith(color: Neon.textHi, letterSpacing: -1)),
          ),
          const SizedBox(height: 4),
          Text(
              s.unlimited
                  ? 'Unlimited VIP: never runs out'
                  : (s.periodEnd == null
                      ? 'Used as you go; recharged credits never expire'
                      : '${s.planName} plan until ${_date(s.periodEnd!)}'),
              style: TextStyle(color: Neon.textLo, fontSize: 13)),
          if (!s.unlimited) ...[
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const ValueKey('wallet-recharge'),
                style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: _buying == null ? () => _rechargeSheet(s) : null,
                icon: const Icon(Icons.add_rounded),
                label: const Text('Recharge'),
              ),
            ),
          ],
          // The pots mean nothing to an unlimited account; a plan with no
          // daily allowance (Free, 2026-12-21) has no "Free Today".
          if (!s.unlimited) ...[
            const SizedBox(height: 14),
            Row(children: [
              if (s.freeDaily > 0) Expanded(child: _pot('Free Today', s.free)),
              Expanded(child: _pot('This Month', s.monthly)),
              Expanded(child: _pot('Credits', s.pack)),
            ]),
          ],
        ]),
      );

  Widget _pot(String label, int n) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: TextStyle(color: Neon.textLo, fontSize: 12)),
        const SizedBox(height: 2),
        Text(WalletService.count(n), style: NeonType.manrope(16, FontWeight.w700).copyWith(color: Neon.textHi)),
      ]);

  /// RECHARGE (owner, 2026-12-21: "a plus button or a recharge button"):
  /// the amounts on sale, one tap each; the payment then runs as before.
  Future<void> _rechargeSheet(WalletSummary s) async {
    final sell = widget.playBuild ? s.playBilling : s.canBuy;
    if (!sell || s.packs.isEmpty) {
      AppFeedback.show(
          widget.playBuild
              ? 'Recharges will be available here through Google Play.'
              : 'Recharge is coming soon.',
          context: context);
      return;
    }
    final packs = [...s.packs]..sort((a, b) => a.pricePaise.compareTo(b.pricePaise));
    final pick = await showModalBottomSheet<WalletPack>(
      context: context,
      backgroundColor: Neon.bg,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Recharge', style: NeonType.manrope(20, FontWeight.w800).copyWith(color: Neon.textHi)),
            const SizedBox(height: 4),
            Text('Credits never expire.', style: TextStyle(color: Neon.textLo, fontSize: 13)),
            const SizedBox(height: 12),
            for (final p in packs)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(56),
                      side: BorderSide(color: Neon.lineBright),
                      padding: const EdgeInsets.symmetric(horizontal: 16)),
                  onPressed: () => Navigator.pop(c, p),
                  child: Row(children: [
                    Text(WalletService.rupees(p.pricePaise),
                        style: NeonType.manrope(18, FontWeight.w800).copyWith(color: Neon.textHi)),
                    const Spacer(),
                    Text('${WalletService.count(p.credits)} credits',
                        style: NeonType.manrope(15, FontWeight.w700).copyWith(color: Neon.violet)),
                  ]),
                ),
              ),
          ]),
        ),
      ),
    );
    if (pick != null && mounted) await _buy(pick.id, '${WalletService.count(pick.credits)} credits');
  }

  /// The price list in the order people meet the things.
  static List<(String, String, int)> _priceRows(Map<String, int> p) => [
        if (p['typed_turn'] != null) ('A Typed Reply', 'One question and its answer', p['typed_turn']!),
        if (p['standard_minute'] != null) ('Standard Voice', 'Per minute of speech', p['standard_minute']!),
        if (p['live_minute'] != null) ('Live Voice', 'Per minute of speech', p['live_minute']!),
        if (p['web_search'] != null) ('A Web Search', 'Looking something up online', p['web_search']!),
        if (p['image'] != null) ('A Picture', 'Created or edited for you', p['image']!),
        if (p['call_minute'] != null) ('An AI Phone Call', 'Per minute, placed for you', p['call_minute']!),
      ];

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  static String _date(DateTime d) => '${d.day} ${_months[d.month - 1]} ${d.year}';
}

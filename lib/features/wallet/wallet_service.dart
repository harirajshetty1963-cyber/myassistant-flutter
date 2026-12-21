import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../ai/config.dart';
import '../../ai/hd_voice.dart';
import '../../services/api_service.dart';

/// ─────────────────────────────────────────────────────────────────────────
///  THE WALLET (owner, 2026-11-28): credits for the month by plan, and
///  recharge packs for more. The server keeps the wallet and decides what
///  everything costs (backend src/billing/); the phone reads GET /wallet
///  and starts a recharge with POST /wallet/buy, which answers with the
///  payment page to open. Credits appear when the payment is confirmed to
///  the server, never because the phone says so.
///
///  `enabled: false` (the server's default) means there is no wallet yet:
///  the old plans screen is shown instead.
/// ─────────────────────────────────────────────────────────────────────────

class WalletPlan {
  const WalletPlan({required this.id, required this.name, required this.pricePaise, required this.credits,
      required this.freeDaily, required this.liveVoice, required this.blurb});
  final String id;
  final String name;
  final int pricePaise;
  final int credits;
  final int freeDaily;
  final bool liveVoice;
  final String blurb;

  static WalletPlan? fromJson(Object? v) {
    if (v is! Map || v['id'] == null) return null;
    return WalletPlan(
      id: '${v['id']}',
      name: '${v['name'] ?? v['id']}',
      pricePaise: _int(v['pricePaise']) ?? 0,
      credits: _int(v['credits']) ?? 0,
      freeDaily: _int(v['freeDaily']) ?? 0,
      liveVoice: v['liveVoice'] == true,
      blurb: '${v['blurb'] ?? ''}',
    );
  }
}

class WalletPack {
  const WalletPack({required this.id, required this.credits, required this.pricePaise});
  final String id;
  final int credits;
  final int pricePaise;

  static WalletPack? fromJson(Object? v) {
    if (v is! Map || v['id'] == null) return null;
    final credits = _int(v['credits']), price = _int(v['pricePaise']);
    if (credits == null || price == null) return null;
    return WalletPack(id: '${v['id']}', credits: credits, pricePaise: price);
  }
}

class WalletEntryRow {
  const WalletEntryRow({required this.at, required this.kind, required this.credits, required this.what});
  final DateTime? at;

  /// grant | purchase | spend
  final String kind;
  final int credits;
  final String what;

  static WalletEntryRow? fromJson(Object? v) {
    if (v is! Map) return null;
    final credits = _int(v['credits']);
    if (credits == null) return null;
    final at = _int(v['at']) ?? 0;
    return WalletEntryRow(
      at: at > 0 ? DateTime.fromMillisecondsSinceEpoch(at) : null,
      kind: '${v['kind'] ?? 'spend'}',
      credits: credits,
      what: '${v['what'] ?? ''}',
    );
  }
}

/// A payment in rupees (2026-12-14): what was bought, for how much, how it went.
class WalletOrder {
  const WalletOrder({required this.id, required this.name, required this.amountPaise, required this.status,
      this.refundedPaise = 0, this.via = '', this.at, this.paidAt});
  final int id;
  final String name;
  final int amountPaise;
  final int refundedPaise;

  /// created | paid | expired | refunded | part_refunded | failed
  final String status;
  final String via;
  final DateTime? at;
  final DateTime? paidAt;

  bool get paid => status == 'paid' || status == 'part_refunded' || status == 'refunded';
  bool get waiting => status == 'created';
  bool get closed => status == 'expired' || status == 'failed';

  /// What the payments list says about it.
  String get statusLabel => switch (status) {
        'paid' => 'Paid',
        'created' => 'Awaiting Payment',
        'expired' => 'Not Completed',
        'failed' => 'Not Completed',
        'refunded' => 'Refunded',
        'part_refunded' => 'Partly Refunded',
        _ => status,
      };

  static WalletOrder? fromJson(Object? v) {
    if (v is! Map) return null;
    final id = _int(v['id']);
    if (id == null) return null;
    DateTime? t(Object? x) {
      final n = _int(x) ?? 0;
      return n > 0 ? DateTime.fromMillisecondsSinceEpoch(n) : null;
    }

    return WalletOrder(
      id: id,
      name: '${v['name'] ?? ''}',
      amountPaise: _int(v['amountPaise']) ?? 0,
      refundedPaise: _int(v['refundedPaise']) ?? 0,
      status: '${v['status'] ?? 'created'}',
      via: '${v['via'] ?? ''}',
      at: t(v['at']),
      paidAt: t(v['paidAt']),
    );
  }
}

/// Invite a friend: both get credits when a NEW account enters the code.
class WalletInvite {
  const WalletInvite({this.code = '', this.link = '', this.friendCredits = 0, this.yourCredits = 0,
      this.joined = 0, this.earned = 0, this.canRedeem = false, this.needsNumber = false});
  final String code;
  final String link;
  final int friendCredits;
  final int yourCredits;
  final int joined;
  final int earned;

  /// This account is new enough, has a verified number, and has not used a code.
  final bool canRedeem;
  final bool needsNumber;

  static WalletInvite fromJson(Object? v) {
    if (v is! Map) return const WalletInvite();
    final link = '${v['link'] ?? ''}';
    return WalletInvite(
      code: '${v['code'] ?? ''}',
      link: link.startsWith('https://') ? link : '',
      friendCredits: _int(v['friendCredits']) ?? 0,
      yourCredits: _int(v['yourCredits']) ?? 0,
      joined: _int(v['joined']) ?? 0,
      earned: _int(v['earned']) ?? 0,
      canRedeem: v['canRedeem'] == true,
      needsNumber: v['needsNumber'] == true,
    );
  }

  /// The invite link with the code in it, so it can fill itself in
  /// ([InviteCode.find] reads it back). A Play Store link carries it as
  /// the install referrer ("ref=CODE"); any other link as ?ref=CODE.
  String get linkWithCode {
    if (link.isEmpty || code.isEmpty) return link;
    final u = Uri.tryParse(link);
    if (u == null) return link;
    final q = Map<String, String>.of(u.queryParameters);
    if (u.host == 'play.google.com') {
      q['referrer'] = 'ref=$code';
    } else {
      q['ref'] = code;
    }
    return u.replace(queryParameters: q).toString();
  }

  /// What is sent to a friend.
  String get shareText => 'Join me on AIRA, my personal AI assistant. Enter my invite code $code in Wallet '
      'and we both get ${WalletService.count(friendCredits)} credits.${link.isEmpty ? '' : '\n$linkWithCode'}';
}

/// Finds a friend's invite code in what was shared (a link with ref=CODE,
/// a Play referrer "ref=CODE", or the words "invite code CODE"), so the
/// Enter Invite Code box can fill itself from the clipboard.
abstract final class InviteCode {
  // The server's alphabet: no 0/O/1/I/L (billing/growth.js).
  static const _c = '[A-HJKMNP-Z2-9]';
  static final _ref = RegExp('(?:[?&]ref=|ref%3D|ref=)($_c{5,12})(?![A-Za-z0-9])', caseSensitive: false);
  static final _words = RegExp('invite code[:\\s]+($_c{5,12})(?![A-Za-z0-9])', caseSensitive: false);

  /// The code in [text], upper-cased; null when there is none (or [own]).
  static String? find(String? text, {String own = ''}) {
    if (text == null || text.isEmpty) return null;
    final m = _ref.firstMatch(text) ?? _words.firstMatch(text);
    final code = m?.group(1)?.toUpperCase();
    if (code == null || code == own.toUpperCase()) return null;
    return code;
  }
}

class WalletSummary {
  const WalletSummary({
    required this.enabled,
    this.enforced = false,
    this.canBuy = false,
    this.playBilling = false,
    this.planId = 'free',
    this.planName = 'Free',
    this.periodEnd,
    this.free = 0,
    this.freeDaily = 0,
    this.monthly = 0,
    this.pack = 0,
    this.prices = const {},
    this.plans = const [],
    this.packs = const [],
    this.activity = const [],
    this.low = false,
    this.invite = const WalletInvite(),
    this.trialDays = 0,
    this.trialCredits = 0,
    this.trialNeedsNumber = false,
    this.welcomed = false,
    this.welcomeCredits = 0,
    this.paisePerCredit = 0,
    this.streakDays = 0,
    this.streakBonus = 0,
    this.streakJustEarned = false,
    this.streakTomorrow = 0,
    this.streakWeekAt = 0,
    this.streakWeekBonus = 0,
    this.orders = const [],
    this.unlimited = false,
  });

  static const off = WalletSummary(enabled: false);

  /// Set by the owner in the admin panel: never runs out, never charged.
  /// The wallet shows "Unlimited", never the server's big placeholder.
  final bool unlimited;

  final bool enabled;

  /// The server refuses what the wallet cannot cover (otherwise it only counts).
  final bool enforced;

  /// Recharges are on sale on this server.
  final bool canBuy;

  /// Google Play purchases are confirmed by this server (the Play build).
  final bool playBilling;
  final String planId;
  final String planName;
  final DateTime? periodEnd;
  final int free;
  final int freeDaily;
  final int monthly;
  final int pack;
  final Map<String, int> prices;
  final List<WalletPlan> plans;
  final List<WalletPack> packs;
  final List<WalletEntryRow> activity;

  /// The server says the credits are nearly used.
  final bool low;
  final WalletInvite invite;

  /// Above zero when the Professional plan's free trial can be started.
  final int trialDays;
  final int trialCredits;

  /// The trial is held back until this account's number is verified
  /// (server, TRIAL_REQUIRE_PHONE, 2026-12-17: `trial.needsNumber`).
  final bool trialNeedsNumber;

  /// True only in the answer that GAVE the welcome credits.
  final bool welcomed;
  final int welcomeCredits;

  /// What a credit costs in the smallest pack on sale; 0 when unknown.
  final double paisePerCredit;

  /// Days in a row the app was opened, and today's gift for it.
  final int streakDays;
  final int streakBonus;

  /// True only in the answer that GAVE today's gift.
  final bool streakJustEarned;
  final int streakTomorrow;
  final int streakWeekAt;
  final int streakWeekBonus;

  /// Payments in rupees, newest first (servers before 2026-12-14 send none).
  final List<WalletOrder> orders;

  /// "₹50" for [credits] at the smallest pack's price; null when unknown.
  String? worth(int credits) {
    final paise = (credits * paisePerCredit).round();
    return paise < 100 ? null : WalletService.rupees((paise / 100).round() * 100);
  }

  int get total => free + monthly + pack;

  static WalletSummary fromJson(Map<String, dynamic> j) {
    if (j['enabled'] != true) return off;
    final plan = j['plan'] is Map ? j['plan'] as Map : const {};
    final c = j['credits'] is Map ? j['credits'] as Map : const {};
    final end = _int(plan['periodEnd']) ?? 0;
    final streak = j['streak'] is Map ? j['streak'] as Map : const {};
    List<T> list<T>(Object? v, T? Function(Object?) parse) =>
        [for (final x in (v is List ? v : const [])) parse(x)].whereType<T>().toList();
    return WalletSummary(
      enabled: true,
      unlimited: plan['unlimited'] == true,
      enforced: j['enforced'] == true,
      canBuy: j['canBuy'] == true,
      playBilling: j['playBilling'] == true,
      planId: '${plan['id'] ?? 'free'}',
      planName: '${plan['name'] ?? 'Free'}',
      periodEnd: end > 0 ? DateTime.fromMillisecondsSinceEpoch(end) : null,
      free: _int(c['free']) ?? 0,
      freeDaily: _int(c['freeDaily']) ?? 0,
      monthly: _int(c['monthly']) ?? 0,
      pack: _int(c['pack']) ?? 0,
      prices: {
        if (j['prices'] is Map)
          for (final e in (j['prices'] as Map).entries)
            if (_int(e.value) != null) '${e.key}': _int(e.value)!,
      },
      plans: list(j['plans'], WalletPlan.fromJson),
      packs: list(j['packs'], WalletPack.fromJson),
      activity: list(j['activity'], WalletEntryRow.fromJson),
      low: j['low'] == true,
      invite: WalletInvite.fromJson(j['invite']),
      trialDays: j['trial'] is Map && (j['trial'] as Map)['available'] == true ? (_int((j['trial'] as Map)['days']) ?? 0) : 0,
      trialCredits: j['trial'] is Map ? (_int((j['trial'] as Map)['credits']) ?? 0) : 0,
      trialNeedsNumber: j['trial'] is Map && (j['trial'] as Map)['needsNumber'] == true,
      welcomed: j['welcomed'] == true,
      welcomeCredits: _int(j['welcome']) ?? 0,
      paisePerCredit: j['paisePerCredit'] is num ? (j['paisePerCredit'] as num).toDouble() : 0,
      streakDays: _int(streak['days']) ?? 0,
      streakBonus: _int(streak['bonus']) ?? 0,
      streakJustEarned: streak['justEarned'] == true,
      streakTomorrow: _int(streak['tomorrow']) ?? 0,
      streakWeekAt: _int(streak['weekAt']) ?? 0,
      streakWeekBonus: _int(streak['weekBonus']) ?? 0,
      orders: list(j['orders'], WalletOrder.fromJson),
    );
  }
}

int? _int(Object? v) => v is int ? v : (v is num ? v.round() : int.tryParse('${v ?? ''}'));

class WalletService {
  WalletService();
  static final WalletService instance = WalletService();

  @visibleForTesting
  Future<Map<String, dynamic>?> Function(String path) getJson = ApiService.getJson;
  @visibleForTesting
  Future<Map<String, dynamic>?> Function(String path, Object body) send =
      (path, body) => ApiService.sendJson(path, body: body);

  final ValueNotifier<WalletSummary?> summary = ValueNotifier(null);

  Future<WalletSummary?> load() async {
    final j = await getJson('/wallet');
    if (j == null) return null;
    final s = WalletSummary.fromJson(j);
    summary.value = s;
    // Credits back (a recharge, a new month): the HD voice returns at once,
    // not after the 30-minute hold of an earlier refusal (2026-12-21).
    if (s.enforced && s.total > 0 && HdVoice.refusedAt.value != null) {
      HdVoice.refusedAt.value = null;
      unawaited(AiConfigStore.instance.refresh().then((_) {}, onError: (_) {}));
    }
    return s;
  }

  /// Starts a recharge. `url` is the payment page to open and `orderId`
  /// the payment to follow; otherwise `message` says why it could not start.
  Future<({String? url, String? message, int? orderId})> buy(String sku) async {
    final j = await send('/wallet/buy', {'sku': sku});
    if (j == null) {
      return (url: null, message: 'Unable to start the recharge. Please check your connection and try again.', orderId: null);
    }
    final url = j['url'];
    if (url is String && url.startsWith('https://')) {
      final id = _int(j['orderId']);
      if (id != null) pendingOrder = id;
      return (url: url, message: null, orderId: id);
    }
    final said = '${j['error'] ?? ''}'.trim();
    return (url: null, message: said.isEmpty ? 'The recharge could not be started. Please try again.' : said, orderId: null);
  }

  /// The payment whose page was opened last, until it is settled.
  int? pendingOrder;

  /// One payment, as the server sees it now; null when it cannot be read.
  Future<WalletOrder?> order(int id) async => WalletOrder.fromJson(await getJson('/wallet/orders/$id'));

  /// Every payment of this account, newest first; null when it cannot be read.
  Future<List<WalletOrder>?> orders() async {
    final j = await getJson('/wallet/orders');
    if (j == null) return null;
    final v = j['orders'];
    return [for (final x in (v is List ? v : const [])) WalletOrder.fromJson(x)].whereType<WalletOrder>().toList();
  }

  /// After the payment page: asks about the payment until it is paid or
  /// closed, or [tries] run out (the webhook usually lands in seconds).
  /// The caller reads the wallet again afterwards.
  Future<WalletOrder?> follow(int id, {int tries = 12, Duration every = const Duration(seconds: 5)}) async {
    WalletOrder? last;
    for (var i = 0; i < tries; i++) {
      last = await order(id);
      if (last != null && !last.waiting) {
        if (pendingOrder == id) pendingOrder = null;
        return last;
      }
      if (i < tries - 1) await Future<void>.delayed(every);
    }
    return last;
  }

  /// A new person enters a friend's invite code. Null on success.
  Future<String?> redeem(String code) => _grow('/wallet/invite', {'code': code.trim()});

  /// Starts the Professional plan's free trial. Null on success.
  Future<String?> startTrial() => _grow('/wallet/trial', const {});

  Future<String?> _grow(String path, Object body) async {
    final j = await send(path, body);
    if (j == null) return 'That did not work. Please check your connection and try again.';
    if (j['ok'] == true) {
      final w = j['wallet'];
      if (w is Map<String, dynamic>) summary.value = WalletSummary.fromJson(w);
      return null;
    }
    final said = '${j['error'] ?? ''}'.trim();
    return said.isEmpty ? 'That did not work. Please try again.' : said;
  }

  /// LIVE VOICE REFUSED FOR CREDITS (the server's 402): the conversation
  /// goes on in the standard voice by itself; this says why, at most once
  /// in ten minutes. [show] is the toast.
  DateTime? _saidAt;
  void onRefused(String message, {required void Function(String) show, DateTime? now}) {
    final text = message.trim();
    if (text.isEmpty) return;
    final at = now ?? DateTime.now();
    if (_saidAt != null && at.difference(_saidAt!) < const Duration(minutes: 10)) return;
    _saidAt = at;
    show(text);
  }

  void reset() {
    summary.value = null;
    pendingOrder = null;
    _saidAt = null;
  }

  /// 12,500 — credits with Indian grouping.
  static String count(int n) {
    var digits = '${n.abs()}';
    var out = '';
    if (digits.length > 3) {
      out = ',${digits.substring(digits.length - 3)}';
      digits = digits.substring(0, digits.length - 3);
      while (digits.length > 2) {
        out = ',${digits.substring(digits.length - 2)}$out';
        digits = digits.substring(0, digits.length - 2);
      }
    }
    return '${n < 0 ? '-' : ''}$digits$out';
  }

  /// ₹199 — whole rupees unless there are paise.
  static String rupees(int paise) =>
      paise % 100 == 0 ? '₹${count(paise ~/ 100)}' : '₹${count(paise ~/ 100)}.${(paise % 100).toString().padLeft(2, '0')}';
}

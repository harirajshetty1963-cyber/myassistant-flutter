// THE WALLET (2026-11-28): what the phone reads, shows and starts.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myassistant/features/premium/premium_plans.dart';
import 'package:myassistant/features/wallet/reward_popup.dart';
import 'package:myassistant/features/wallet/wallet_screen.dart';
import 'package:myassistant/features/wallet/wallet_service.dart';

Map<String, dynamic> _summary({bool canBuy = true, bool enforced = false}) => {
      'enabled': true,
      'enforced': enforced,
      'canBuy': canBuy,
      'plan': {'id': 'plus', 'name': 'Plus', 'liveVoice': true,
        'periodEnd': DateTime(2026, 12, 28).millisecondsSinceEpoch},
      'credits': {'free': 60, 'freeDaily': 100, 'monthly': 1240, 'pack': 5000, 'total': 6300},
      'prices': {'typed_turn': 20, 'standard_minute': 65, 'live_minute': 320, 'web_search': 50, 'image': 500, 'call_minute': 250},
      'plans': [
        {'id': 'free', 'name': 'Free', 'pricePaise': 0, 'credits': 0, 'freeDaily': 100, 'liveVoice': false},
        {'id': 'plus', 'name': 'Plus', 'pricePaise': 19900, 'credits': 1500, 'freeDaily': 100, 'liveVoice': true},
        {'id': 'pro', 'name': 'Pro', 'pricePaise': 49900, 'credits': 5000, 'freeDaily': 100, 'liveVoice': true},
      ],
      'packs': [
        {'id': 'pack_1000', 'credits': 1000, 'pricePaise': 9900},
        {'id': 'pack_10000', 'credits': 10000, 'pricePaise': 99900},
      ],
      'activity': [
        {'id': 3, 'at': DateTime(2026, 11, 28).millisecondsSinceEpoch, 'kind': 'spend', 'credits': -320, 'what': 'Live voice, 1 min'},
        {'id': 2, 'at': DateTime(2026, 11, 27).millisecondsSinceEpoch, 'kind': 'purchase', 'credits': 5000, 'what': '5,000 credits'},
      ],
    };

WalletService _service(Map<String, dynamic>? Function() summary,
    {Map<String, dynamic>? Function(Object body)? onBuy, List<Object>? sent,
    Map<String, dynamic>? Function(int id)? order}) {
  final s = WalletService();
  s.getJson = (path) async {
    if (path.startsWith('/wallet/orders/')) {
      final id = int.parse(path.split('/').last);
      return order == null ? _order(id, 'paid') : order(id);
    }
    if (path != '/wallet') throw StateError('unexpected path $path');
    return summary();
  };
  s.send = (path, body) async {
    expect(path, '/wallet/buy');
    sent?.add(body);
    return onBuy == null ? {'url': 'https://rzp.io/i/abc', 'orderId': 1} : onBuy(body);
  };
  return s;
}

Map<String, dynamic> _order(int id, String status) => {
      'id': id, 'name': '1,000 credits', 'amountPaise': 9900, 'status': status, 'via': 'Razorpay',
      'at': DateTime(2026, 12, 14).millisecondsSinceEpoch,
      'paidAt': status == 'paid' ? DateTime(2026, 12, 14).millisecondsSinceEpoch : 0,
    };

Future<void> _pump(WidgetTester tester, Widget child) async {
  tester.view.physicalSize = const Size(1080, 6400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: child));
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  test('numbers are written the Indian way', () {
    expect(WalletService.count(0), '0');
    expect(WalletService.count(1500), '1,500');
    expect(WalletService.count(123456), '1,23,456');
    expect(WalletService.count(-320), '-320');
    expect(WalletService.rupees(19900), '₹199');
    expect(WalletService.rupees(149900), '₹1,499');
    expect(WalletService.rupees(9950), '₹99.50');
  });

  test('what the server sends: off, full, and malformed', () {
    expect(WalletSummary.fromJson({'enabled': false}).enabled, isFalse);
    expect(WalletSummary.fromJson({}).enabled, isFalse, reason: 'an older server has no wallet');
    final s = WalletSummary.fromJson(_summary());
    expect([s.planId, s.free, s.monthly, s.pack, s.total], ['plus', 60, 1240, 5000, 6300]);
    expect(s.periodEnd, DateTime(2026, 12, 28));
    expect(s.prices['live_minute'], 320);
    expect(s.plans.length, 3);
    expect(s.packs.last.credits, 10000);
    final odd = WalletSummary.fromJson({
      'enabled': true, 'plan': 'x', 'credits': null, 'prices': {'typed_turn': 'twenty', 'image': 500.0},
      'plans': [null, {'name': 'no id'}, {'id': 'pro'}], 'packs': [{'id': 'p'}], 'activity': ['x', {'credits': -5}],
    });
    expect(odd.enabled, isTrue);
    expect(odd.total, 0);
    expect(odd.prices, {'image': 500});
    expect(odd.plans.single.id, 'pro');
    expect(odd.packs, isEmpty);
    expect(odd.activity.single.credits, -5);
  });

  test('starting a recharge: a page to open, the server\'s refusal, or no connection', () async {
    final sent = <Object>[];
    expect((await _service(_summary, sent: sent).buy('pack_1000')).url, 'https://rzp.io/i/abc');
    expect(sent.single, {'sku': 'pack_1000'});
    final refused = await _service(_summary,
        onBuy: (_) => {'error': 'Recharges are not available yet. Please try again later.', 'rejected': true}).buy('pro');
    expect(refused.url, isNull);
    expect(refused.message, 'Recharges are not available yet. Please try again later.');
    final offline = await _service(_summary, onBuy: (_) => null).buy('pro');
    expect(offline.message, contains('check your connection'));
    // Only an https page is ever opened.
    final bad = await _service(_summary, onBuy: (_) => {'url': 'intent://evil'}).buy('pro');
    expect(bad.url, isNull);
  });

  test('the plans screen no longer promises voice minutes per day or unlimited chat', () {
    for (final p in premiumPlans) {
      for (final line in [...p.highlights, ...p.includes]) {
        expect(line.toLowerCase().contains('per day'), isFalse, reason: line);
        expect(line.contains('Unlimited chat') || line.contains('Unlimited typed'), isFalse, reason: line);
      }
    }
  });

  testWidgets('the wallet: the balance, Recharge, what things cost and activity; no plans', (tester) async {
    final free = {..._summary(), 'plan': {'id': 'free', 'name': 'Free'},
      'credits': {'free': 0, 'freeDaily': 0, 'monthly': 0, 'pack': 50, 'total': 50}};
    await _pump(tester, WalletScreen(service: _service(() => free), playBuild: false));
    expect(tester.takeException(), isNull);
    expect(find.text('50'), findsWidgets);
    expect(find.text('Used as you go; recharged credits never expire'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Recharge'), findsOneWidget);
    expect(find.text('Free Today'), findsNothing, reason: 'no daily pot');
    // Three tiers only (2026-12-21): no plans, trial or invites here.
    expect(find.text('Get More Credits'), findsNothing);
    expect(find.text('Monthly Plans'), findsNothing);
    expect(find.text('Pro'), findsNothing);
    // What things cost, open; and the activity.
    expect(find.text('320 credits'), findsOneWidget);
    expect(find.text('Live voice, 1 min'), findsOneWidget);
    expect(find.text('+5,000'), findsOneWidget);
  });

  testWidgets('an Unlimited VIP sees Unlimited and no Recharge', (tester) async {
    final vip = {..._summary(), 'plan': {'id': 'pro', 'name': 'Pro', 'unlimited': true},
      'credits': {'free': 0, 'freeDaily': 0, 'monthly': 0, 'pack': 1000000000, 'total': 1000000000}};
    await _pump(tester, WalletScreen(service: _service(() => vip), playBuild: false));
    expect(find.text('Unlimited'), findsOneWidget);
    expect(find.text('Unlimited VIP: never runs out'), findsOneWidget);
    expect(find.textContaining('1,000,000,000'), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Recharge'), findsNothing);
  });

  testWidgets('Recharge: pick an amount, the payment page opens; back in the app the wallet is read again', (tester) async {
    final sent = <Object>[];
    final opened = <String>[];
    var loads = 0;
    final service = _service(() {
      loads++;
      return _summary();
    }, sent: sent);
    await _pump(tester, WalletScreen(service: service, playBuild: false, openUrl: (u) async {
      opened.add(u);
      return true;
    }));
    expect(loads, 1);
    await tester.tap(find.widgetWithText(FilledButton, 'Recharge'));
    await tester.pumpAndSettle();
    expect(find.text('₹999'), findsOneWidget);
    expect(find.text('10,000 credits'), findsOneWidget);
    await tester.tap(find.text('₹99'));
    await tester.pumpAndSettle();
    expect(sent, [{'sku': 'pack_1000'}]);
    expect(opened, ['https://rzp.io/i/abc']);
    expect(find.textContaining('Complete the payment'), findsOneWidget);
    for (final st in const [
      AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused,
      AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(st);
    }
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(loads, 2, reason: 'the credits arrive from the server, not from the phone');
    expect(find.textContaining('Payment received'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
  });

  test('a payment: parsed from the server, and followed until it is settled', () async {
    final o = WalletOrder.fromJson(_order(7, 'part_refunded'))!;
    expect([o.id, o.amountPaise, o.paid, o.waiting, o.statusLabel], [7, 9900, true, false, 'Partly Refunded']);
    expect(WalletOrder.fromJson(_order(8, 'expired'))!.closed, isTrue);
    expect(WalletOrder.fromJson(_order(9, 'created'))!.statusLabel, 'Awaiting Payment');
    expect(WalletOrder.fromJson('junk'), isNull);
    expect(WalletOrder.fromJson({'name': 'x'}), isNull);
    // An older server sends no payments: none are shown.
    expect(WalletSummary.fromJson(_summary()).orders, isEmpty);
    expect(WalletSummary.fromJson({..._summary(), 'orders': [_order(1, 'paid'), 'junk']}).orders.length, 1);

    var asked = 0;
    final s = _service(_summary, order: (id) => _order(id, ++asked < 3 ? 'created' : 'paid'));
    final r = await s.buy('pack_1000');
    expect(r.orderId, 1);
    expect(s.pendingOrder, 1);
    final done = await s.follow(1, tries: 5, every: Duration.zero);
    expect(done!.paid, isTrue);
    expect(asked, 3);
    expect(s.pendingOrder, isNull);
    // Never settled within the tries: the last answer, still waiting.
    final stuck = _service(_summary, order: (id) => _order(id, 'created'));
    expect((await stuck.follow(2, tries: 2, every: Duration.zero))!.waiting, isTrue);
  });

  testWidgets('a payment not completed says so, and nothing was charged', (tester) async {
    final service = _service(_summary, order: (id) => _order(id, 'expired'));
    await _pump(tester, WalletScreen(service: service, playBuild: false, openUrl: (u) async => true));
    await service.buy('pack_1000');
    final state = tester.state(find.byType(WalletScreen)) as dynamic;
    await state.confirmForTest();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('not completed'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('the wallet lists payments in rupees and links pricing and refunds', (tester) async {
    await _pump(tester, WalletScreen(
        service: _service(() => {..._summary(), 'orders': [_order(3, 'paid'), _order(2, 'expired')]}), playBuild: false));
    expect(find.text('PAYMENTS'), findsOneWidget);
    expect(find.text('₹99'), findsWidgets);
    expect(find.textContaining('Not Completed'), findsOneWidget);
    expect(find.text('Refunds and Cancellations'), findsOneWidget);
    expect(find.text('Pricing'), findsOneWidget);
  });

  testWidgets('no answer from the server is not "no wallet": the wallet offers Retry', (tester) async {
    await _pump(tester, WalletEntry(service: _service(() => null)));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(WalletScreen), findsOneWidget);
    expect(find.text('Unable to Load Your Wallet'), findsOneWidget);
  });

  testWidgets('no sale on a Google Play build without Play billing, nor when the server cannot sell', (tester) async {
    await _pump(tester, WalletScreen(service: _service(_summary), playBuild: true));
    expect(find.textContaining('through Google Play'), findsOneWidget);
    // Play does not allow its app to lead to prices paid outside Play.
    expect(find.text('Pricing'), findsNothing);
    expect(find.textContaining('Razorpay'), findsNothing);
    await _pump(tester, WalletScreen(key: UniqueKey(), service: _service(() => _summary(canBuy: false)), playBuild: false));
    expect(find.textContaining('Recharge is coming soon'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Recharge'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('₹99'), findsNothing, reason: 'no amounts when nothing can be sold');
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('the way in shows the wallet when the server has one', (tester) async {
    await _pump(tester, WalletEntry(service: _service(_summary)));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(WalletScreen), findsOneWidget);
  });

  group('growth: invites, the trial, running low', () {
    Map<String, dynamic> grown({bool low = false, bool canRedeem = true, bool trial = true}) => {
          ..._summary(canBuy: false),
          'low': low,
          'invite': {'code': 'ABC2345', 'link': 'https://example.test/get', 'friendCredits': 500, 'yourCredits': 500,
            'joined': 2, 'earned': 1000, 'canRedeem': canRedeem, 'needsNumber': false},
          'trial': {'available': trial, 'days': 14, 'credits': 3000, 'plan': 'professional'},
        };
    WalletService svc(List<(String, Object)> sent, {Map<String, dynamic>? Function(String path)? answer}) {
      final s = WalletService();
      s.getJson = (_) async => grown();
      s.send = (path, body) async {
        sent.add((path, body));
        return answer == null ? {'ok': true, 'wallet': grown(canRedeem: false, trial: false)} : answer(path);
      };
      return s;
    }

    test('what the server sends is read; an older server has none of it', () {
      final s = WalletSummary.fromJson(grown(low: true));
      expect([s.low, s.invite.code, s.invite.joined, s.invite.canRedeem, s.trialDays, s.trialCredits],
          [true, 'ABC2345', 2, true, 14, 3000]);
      expect(s.invite.shareText, contains('ABC2345'));
      expect(s.invite.shareText, contains('https://example.test/get'));
      final old = WalletSummary.fromJson(_summary());
      expect([old.low, old.invite.code, old.trialDays], [false, '', 0]);
      expect(WalletInvite.fromJson({'code': 'X', 'link': 'intent://evil'}).link, '');
    });

    test('a refused code says the server\'s words', () async {
      final s = svc([], answer: (_) => {'error': 'That invite code is not valid.', 'rejected': true});
      expect(await s.redeem('nope'), 'That invite code is not valid.');
      expect(await svc([], answer: (_) => null).redeem('x'), contains('check your connection'));
    });

    test('live voice refused for credits is said once in ten minutes', () {
      final s = WalletService();
      final said = <String>[];
      final t0 = DateTime(2026, 12, 2, 10);
      s.onRefused('You are out of credits for live voice.', show: said.add, now: t0);
      s.onRefused('You are out of credits for live voice.', show: said.add, now: t0.add(const Duration(minutes: 3)));
      s.onRefused('You are out of credits for live voice.', show: said.add, now: t0.add(const Duration(minutes: 11)));
      s.onRefused('  ', show: said.add, now: t0.add(const Duration(hours: 1)));
      expect(said.length, 2);
    });
  });

  group('gifts are celebrated once', () {
    Map<String, dynamic> withGift({bool welcomed = false, bool earned = false}) => {
          ..._summary(),
          'welcomed': welcomed, 'welcome': 500, 'paisePerCredit': 9.9,
          'streak': {'days': 3, 'bonus': earned ? 15 : 0, 'justEarned': earned, 'tomorrow': 20, 'weekAt': 7, 'weekBonus': 100},
        };

    test('welcome credits: the real number and what it is worth', () {
      final r = Reward.from(WalletSummary.fromJson(withGift(welcomed: true)))!;
      expect([r.title, r.credits], ['Welcome Gift', 500]);
      expect(r.lines.first, 'Worth ₹50, added to your wallet.');
      expect(r.lines.last, 'Plus 100 free credits every day.');
    });

    test('the coming-back gift: the day, tomorrow, and the week ahead', () {
      final r = Reward.from(WalletSummary.fromJson(withGift(earned: true)))!;
      expect([r.title, r.credits, r.badge], ['3 Days in a Row', 15, 'Day 3']);
      expect(r.lines, ['Come back tomorrow for 20 more.', '100 bonus credits in 4 days.']);
    });

    test('nothing to celebrate when the server gave nothing now, or has no wallet', () {
      expect(Reward.from(WalletSummary.fromJson(withGift())), isNull);
      expect(Reward.from(WalletSummary.off), isNull);
      expect(Reward.from(WalletSummary.fromJson(_summary())), isNull, reason: 'an older server');
    });

    testWidgets('over Home the gift pops up once, counts up, and closes', (tester) async {
      var loads = 0;
      final s = WalletService();
      s.getJson = (_) async => withGift(earned: loads++ == 0);
      await tester.pumpWidget(MaterialApp(home: RewardWatcher(service: s, child: const Scaffold(body: Text('Home')))));
      expect(find.text('3 Days in a Row'), findsNothing);
      await tester.pump(const Duration(milliseconds: 1300));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('3 Days in a Row'), findsOneWidget);
      expect(find.text('+15'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
      await tester.pumpAndSettle();
      expect(find.text('3 Days in a Row'), findsNothing);
      expect(find.text('Home'), findsOneWidget);
      expect(loads, 1);
    });

  });
}

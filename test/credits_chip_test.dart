// YOUR CREDITS ON HOME (owner, 2026-12-21): the number, "Unlimited", hidden
// with the wallet off, and read again after the assistant is used.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myassistant/features/wallet/credits_chip.dart';
import 'package:myassistant/features/wallet/wallet_service.dart';

Map<String, dynamic> _wallet({int pack = 50, bool unlimited = false}) => {
      'enabled': true,
      'plan': {'id': 'free', 'name': 'Free', 'unlimited': unlimited},
      'credits': {'free': 0, 'freeDaily': 0, 'monthly': 0, 'pack': unlimited ? 1000000000 : pack,
        'total': unlimited ? 1000000000 : pack},
    };

void main() {
  late WalletService service;
  late int reads;
  late Map<String, dynamic>? answer;

  setUp(() {
    reads = 0;
    answer = _wallet();
    service = WalletService();
    service.getJson = (path) async {
      reads++;
      return answer;
    };
  });

  Future<ChangeNotifier> pump(WidgetTester tester) async {
    final activity = ChangeNotifier();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Center(child: CreditsChip(service: service, listenTo: activity))),
    ));
    await tester.pumpAndSettle();
    return activity;
  }

  test('labels', () {
    expect(CreditsChip.label(WalletSummary.fromJson(_wallet())), '50 credits');
    expect(CreditsChip.label(WalletSummary.fromJson(_wallet(pack: 1))), '1 credit');
    expect(CreditsChip.label(WalletSummary.fromJson(_wallet(pack: 1250))), '1,250 credits');
    expect(CreditsChip.label(WalletSummary.fromJson(_wallet(unlimited: true))), 'Unlimited');
  });

  testWidgets('shows the balance', (tester) async {
    await pump(tester);
    expect(find.text('50 credits'), findsOneWidget);
  });

  testWidgets('an unlimited account sees Unlimited, never the big number', (tester) async {
    answer = _wallet(unlimited: true);
    await pump(tester);
    expect(find.text('Unlimited'), findsOneWidget);
    expect(find.textContaining('1,000,000,000'), findsNothing);
  });

  testWidgets('hidden while the wallet is off or unreachable', (tester) async {
    answer = {'enabled': false};
    await pump(tester);
    expect(find.textContaining('credit'), findsNothing);
    answer = null;
    service = WalletService()..getJson = (_) async => null;
    await pump(tester);
    expect(find.textContaining('credit'), findsNothing);
  });

  testWidgets('read again after the assistant is used, the number going down', (tester) async {
    final activity = await pump(tester);
    expect(reads, 1);
    answer = _wallet(pack: 30);
    activity.notifyListeners();
    activity.notifyListeners(); // a burst of activity is one read
    await tester.pump(const Duration(seconds: 21));
    await tester.pumpAndSettle();
    expect(reads, 2);
    expect(find.text('30 credits'), findsOneWidget);
  });
}

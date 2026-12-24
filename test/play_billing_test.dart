import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:myassistant/features/wallet/play_billing.dart';
import 'package:myassistant/features/wallet/wallet_service.dart';

class FakeStore extends Fake implements InAppPurchase {
  final updates = StreamController<List<PurchaseDetails>>.broadcast();
  final restores = <String?>[];
  bool starts = true;

  @override
  Stream<List<PurchaseDetails>> get purchaseStream => updates.stream;
  @override
  Future<bool> isAvailable() async => true;
  @override
  Future<void> restorePurchases({String? applicationUserName}) async => restores.add(applicationUserName);
  @override
  Future<ProductDetailsResponse> queryProductDetails(Set<String> ids) async => ProductDetailsResponse(productDetails: [
        for (final id in ids)
          ProductDetails(id: id, title: id, description: '', price: '1', rawPrice: 1, currencyCode: 'INR'),
      ], notFoundIDs: const []);
  @override
  Future<bool> buyConsumable({required PurchaseParam purchaseParam, bool autoConsume = true}) async => starts;
}

PurchaseDetails purchase(String sku, String token, [PurchaseStatus status = PurchaseStatus.purchased]) => PurchaseDetails(
      productID: sku,
      verificationData: PurchaseVerificationData(
          localVerificationData: '{}', serverVerificationData: token, source: 'google_play'),
      transactionDate: '0',
      status: status,
    );

void main() {
  final billing = PlayBilling.instance;

  test('a purchase is sent to the server with its token, and credited', () async {
    Object? sent;
    var refreshed = false;
    billing.send = (path, body) async {
      expect(path, '/wallet/play');
      sent = body;
      return {'ok': true, 'credited': true};
    };
    billing.onCredited = () => refreshed = true;
    expect(await billing.redeem(purchase('pack_5000', 'tok-1')), isNull);
    expect(sent, {'productId': 'pack_5000', 'purchaseToken': 'tok-1'});
    expect(refreshed, isTrue);
  });

  test('the server refusing a purchase shows its reason', () async {
    billing.send = (path, body) async => {'error': 'This purchase belongs to another account.', 'rejected': true};
    expect(await billing.redeem(purchase('plus', 'tok-2')), 'This purchase belongs to another account.');
  });

  test('no answer leaves the purchase for a retry and says so', () async {
    billing.send = (path, body) async => null;
    expect(await billing.redeem(purchase('plus', 'tok-3')), contains('added automatically'));
  });

  // 2026-12-24: Android never delivers an unfinished purchase by itself.
  test('a paid but uncredited purchase is asked for and credited, quietly', () async {
    final store = FakeStore();
    billing.store = () => store;
    final sent = <Object>[];
    billing.send = (path, body) async {
      sent.add(body);
      return {'ok': true};
    };
    final t = DateTime(2026, 12, 24, 10);
    await billing.recover(userId: 7, now: t);
    await billing.recover(userId: 7, now: t.add(const Duration(seconds: 5)));
    expect(store.restores, ['7'], reason: 'not twice within 30 seconds');
    store.updates.add([purchase('pack_1000', 'old', PurchaseStatus.restored)]);
    await Future<void>.delayed(Duration.zero);
    expect(sent, hasLength(1));

    // A purchase in progress is answered only by its own result.
    String? said = 'waiting';
    final buying = billing.buy('plus', userId: 7).then((v) => said = v);
    await Future<void>.delayed(Duration.zero);
    store.updates.add([purchase('pack_1000', 'old', PurchaseStatus.restored)]);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(said, 'waiting');
    store.updates.add([purchase('plus', 'new')]);
    await buying;
    expect(said, isNull);

    // Play refuses to start it (usually an earlier one is still open): look again.
    store.starts = false;
    expect(await billing.buy('plus', userId: 7), contains('could not be started'));
    await Future<void>.delayed(Duration.zero);
    expect(store.restores, hasLength(2));
  });

  test('a pack Play says is already owned is fetched, not tried again', () async {
    final store = FakeStore();
    billing.store = () => store;
    await billing.close();
    final buying = billing.buy('pack_1000', userId: 7);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    store.updates.add([
      purchase('pack_1000', '', PurchaseStatus.error)
        ..error = IAPError(source: 'google_play', code: 'purchase_error', message: 'BillingResponse.itemAlreadyOwned'),
    ]);
    expect(await buying, contains('earlier payment'));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(store.restores, ['7']);
  });

  test('the wallet knows whether this server confirms Play purchases', () {
    expect(WalletSummary.fromJson({'enabled': true, 'playBilling': true}).playBilling, isTrue);
    expect(WalletSummary.fromJson({'enabled': true}).playBilling, isFalse);
  });
}

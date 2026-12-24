import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:in_app_purchase/in_app_purchase.dart';

import '../../core/log.dart';
import '../../services/api_service.dart';

/// GOOGLE PLAY BILLING (2026-12-03). The Play build may not sell digital
/// goods through our own payment page, so plans and packs are bought here.
///
/// Every product is a one-time, consumable product whose id is the server's
/// sku (plus, pro, professional, pack_1000, pack_5000, pack_10000). Play
/// takes the payment; the server checks the token with Google, adds the
/// credits once and consumes the purchase (POST /wallet/play,
/// billing/play.js). The account id rides along as Play's obfuscated
/// account id, so a token cannot be redeemed by another account.
///
/// A purchase still unconfirmed when the app closes (a pending UPI payment,
/// a lost connection) is NOT delivered again by itself on Android: Play has
/// to be asked ([recover], 2026-12-24). The app asks at sign-in, when the
/// wallet opens and when it returns to the wallet. The server's answer is
/// idempotent, so nothing is lost or doubled.
class PlayBilling {
  PlayBilling._();
  static final PlayBilling instance = PlayBilling._();

  @visibleForTesting
  InAppPurchase Function() store = () => InAppPurchase.instance;

  @visibleForTesting
  Future<Map<String, dynamic>?> Function(String path, Object body) send =
      (path, body) => ApiService.sendJson(path, body: body);

  /// Called after the server confirmed a purchase, to refresh the wallet.
  VoidCallback? onCredited;

  StreamSubscription<List<PurchaseDetails>>? _sub;
  Completer<String?>? _waiting;
  String? _waitingSku;
  int? _buyer;
  DateTime? _recoveredAt;

  /// Asks Play for purchases that were paid but never credited; they arrive
  /// as `restored` and are sent to the server. Quiet, and at most once every
  /// 30 seconds.
  Future<void> recover({required int userId, DateTime? now}) async {
    final t = now ?? DateTime.now();
    final last = _recoveredAt;
    if (_waiting != null || (last != null && t.difference(last) < const Duration(seconds: 30))) return;
    _recoveredAt = t;
    try {
      final iap = store();
      if (!await iap.isAvailable()) return;
      listen();
      await iap.restorePurchases(applicationUserName: '$userId');
    } catch (e) {
      AppLog.add('play', 'recover: $e');
    }
  }

  /// Starts listening for purchase updates. Safe to call more than once.
  void listen() {
    if (_sub != null) return;
    try {
      _sub = store().purchaseStream.listen(_onUpdates,
          onError: (Object e) => AppLog.add('play', 'purchase stream: $e'));
    } catch (e) {
      AppLog.add('play', 'billing unavailable: $e');
    }
  }

  /// Buys [sku] for the signed-in account [userId]. Resolves to null when
  /// the credits were added, otherwise to a sentence for the user.
  Future<String?> buy(String sku, {required int userId}) async {
    if (_waiting != null) return 'A purchase is already in progress.';
    try {
      final iap = store();
      if (!await iap.isAvailable()) {
        return 'Google Play is not available on this phone. Please check that the Play Store is installed and signed in.';
      }
      final r = await iap.queryProductDetails({sku});
      if (r.productDetails.isEmpty) {
        return 'This plan is not available on Google Play yet. Please try again later.';
      }
      listen();
      final waiting = _waiting = Completer<String?>();
      _waitingSku = sku;
      _buyer = userId;
      final started = await iap.buyConsumable(
        purchaseParam: PurchaseParam(
            productDetails: r.productDetails.first,
            applicationUserName: '$userId'),
        // The server consumes it once the credits are added.
        autoConsume: false,
      );
      if (!started) {
        _waiting = null;
        // Often an earlier purchase of the same pack that was never credited.
        _recoveredAt = null;
        unawaited(recover(userId: userId));
        return 'The purchase could not be started. Please try again in a moment.';
      }
      return await waiting.future.timeout(const Duration(minutes: 10),
          onTimeout: () => 'Your purchase is still being confirmed. Your credits appear in the wallet as soon as Google Play confirms it.');
    } catch (e) {
      AppLog.add('play', 'buy $sku: $e');
      return 'The purchase could not be completed. Please try again.';
    } finally {
      _waiting = null;
      _waitingSku = null;
    }
  }

  /// Stops listening (a test starting afresh with another store).
  @visibleForTesting
  Future<void> close() async {
    await _sub?.cancel();
    _sub = null;
    _recoveredAt = null;
  }

  void _finish(String? message) {
    final w = _waiting;
    if (w != null && !w.isCompleted) w.complete(message);
  }

  Future<void> _onUpdates(List<PurchaseDetails> updates) async {
    for (final p in updates) {
      switch (p.status) {
        case PurchaseStatus.pending:
          AppLog.add('play', '${p.productID} pending');
          _finish('Your payment is pending. Your credits appear in the wallet as soon as Google Play confirms it.');
        case PurchaseStatus.canceled:
          _finish('The purchase was cancelled.');
        case PurchaseStatus.error:
          AppLog.add('play', '${p.productID} error: ${p.error?.code}');
          if ('${p.error?.message} ${p.error?.details}'.contains('itemAlreadyOwned')) {
            // Paid for earlier and never credited: fetch that purchase now.
            final uid = _buyer;
            _finish('An earlier payment for this pack is being confirmed. Your credits appear in the wallet shortly.');
            _waiting = null;
            _recoveredAt = null;
            if (uid != null) unawaited(recover(userId: uid));
          } else {
            _finish('The purchase could not be completed. Please try again.');
          }
        case PurchaseStatus.purchased:
          final said = await redeem(p);
          // An earlier pending payment can complete during another purchase.
          if (_waitingSku == null || _waitingSku == p.productID) _finish(said);
        case PurchaseStatus.restored:
          final said = await redeem(p);
          if (said != null) AppLog.add('play', '${p.productID} still open: $said');
      }
    }
  }

  /// Sends one purchase to the server. Null when it is credited (now or
  /// before); otherwise the reason, and the purchase is left for a retry.
  @visibleForTesting
  Future<String?> redeem(PurchaseDetails p) async {
    final j = await send('/wallet/play', {
      'productId': p.productID,
      'purchaseToken': p.verificationData.serverVerificationData,
    });
    if (j == null) {
      return 'Your payment was received, but the credits could not be added yet. They are added automatically the next time you open the wallet.';
    }
    if (j['ok'] == true) {
      if (p.pendingCompletePurchase) {
        try {
          await store().completePurchase(p);
        } catch (e) {
          AppLog.add('play', 'complete ${p.productID}: $e');
        }
      }
      onCredited?.call();
      return null;
    }
    final said = '${j['error'] ?? ''}'.trim();
    return said.isEmpty ? 'The purchase could not be confirmed. Please try again.' : said;
  }
}

import 'dart:async';

import 'package:flutter/material.dart';

import '../../design/neon_tokens.dart';
import '../assistant/state/assistant_engine.dart';
import 'wallet_screen.dart';
import 'wallet_service.dart';

/// YOUR CREDITS, ALWAYS IN SIGHT (owner, 2026-12-21: "the user should be
/// able to know how much credits he has"). A small pill beside search on
/// Home: "50 credits", or "Unlimited" for an account the owner set so. A tap
/// opens the Wallet.
///
/// Read from GET /wallet on start, whenever the app comes back to the
/// front, and after the assistant has been used (at most every 20 s), so
/// the number goes down as credits are spent. Hidden while the wallet is
/// off on the server or has never answered.
class CreditsChip extends StatefulWidget {
  const CreditsChip({super.key, this.service, this.listenTo});

  /// Test seams: default to [WalletService.instance] and the assistant.
  final WalletService? service;
  final Listenable? listenTo;

  /// "50 credits" · "1 credit" · "1,250 credits" · "Unlimited".
  static String label(WalletSummary s) {
    if (s.unlimited) return 'Unlimited';
    final n = s.total < 0 ? 0 : s.total;
    return '${WalletService.count(n)} ${n == 1 ? 'credit' : 'credits'}';
  }

  @override
  State<CreditsChip> createState() => _CreditsChipState();
}

class _CreditsChipState extends State<CreditsChip> with WidgetsBindingObserver {
  WalletService get _service => widget.service ?? WalletService.instance;
  Listenable get _activity => widget.listenTo ?? AssistantEngine.instance;
  DateTime _last = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _pending;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _activity.addListener(_onActivity);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _pending?.cancel();
    _activity.removeListener(_onActivity);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  /// The assistant did something: read the balance again soon, not on
  /// every frame of a conversation.
  void _onActivity() {
    if (_pending != null) return;
    final wait = const Duration(seconds: 20) - DateTime.now().difference(_last);
    _pending = Timer(wait.isNegative ? const Duration(seconds: 3) : wait, () {
      _pending = null;
      unawaited(_refresh());
    });
  }

  Future<void> _refresh() async {
    _last = DateTime.now();
    try {
      await _service.load();
    } catch (_) {}
  }

  Future<void> _open() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => WalletEntry(service: _service)));
    unawaited(_refresh());
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<WalletSummary?>(
      valueListenable: _service.summary,
      builder: (context, s, _) {
        if (s == null || !s.enabled) return const SizedBox.shrink();
        final text = CreditsChip.label(s);
        final low = !s.unlimited && s.low;
        return Padding(
          padding: const EdgeInsets.only(right: 8),
          child: Semantics(
            button: true,
            label: s.unlimited ? 'Unlimited credits. Opens your wallet' : '$text. Opens your wallet',
            child: ExcludeSemantics(
              child: InkWell(
                onTap: _open,
                borderRadius: BorderRadius.circular(24),
                child: ConstrainedBox(
                  // A 48 dp target, however short the text.
                  constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: low ? Neon.warning : Neon.lineBright),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(s.unlimited ? Icons.all_inclusive_rounded : Icons.toll_rounded,
                              size: 16, color: low ? Neon.warning : Neon.violet),
                          const SizedBox(width: 6),
                          Text(
                            text,
                            style: NeonType.manrope(13, FontWeight.w700)
                                .copyWith(color: low ? Neon.warningInk : Neon.textHi),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../ai/config.dart';
import '../ai/hd_voice.dart';
import '../ai/live_voice.dart';
import '../design/accent_controller.dart';
import '../features/home/home_memory.dart';
import '../design/apple_kit.dart';
import '../design/motion.dart' show showAppSheet;
import '../design/dock_metrics.dart';
import '../design/neon_tokens.dart';
import '../design/neon_widgets.dart';
import '../design/theme_controller.dart';
import '../services/voice_choice.dart';
import '../services/api_service.dart';
import '../services/assistant_identity.dart';
import '../services/auth_service.dart';
import '../features/assistant/state/assistant_engine.dart';
import '../features/wallet/wallet_screen.dart';
import '../features/wallet/wallet_service.dart';
import 'account_section.dart';
import 'help_feedback_sheet.dart';
import 'app_lock_section.dart';
import 'notification_settings_screen.dart';
import 'standing_rules_screen.dart';
import 'theme_colour_screen.dart';
import 'voice_picker_screen.dart';
import 'avatar_identity_screen.dart';
import 'memory_screen.dart';
import 'overlay_section.dart';
import 'your_name_sheet.dart';
import '../services/app_feedback.dart';
import '../services/app_update_service.dart';
import '../features/widgets/widget_picker.dart';

/// ─────────────────────────────────────────────────────────────────────────
///  THE YOU TAB — who you are, how the assistant sounds and looks, and the
///  account.
///
///  REDESIGN (2026-12-18). It was one list of about 14 groups, many of a
///  single row, with the user's own name near the bottom. Now, top to
///  bottom:
///    1. a profile header (the one lit card): you, and your assistant;
///    2. quick switches: Dark Mode, HD Voice, News on Home;
///    3. your plan and credits;
///    4. Assistant · Appearance · Notifications · Privacy & Security ·
///       Account · About — one icon colour per group.
///
///  The name: tap the assistant row in the header to type one, or just say
///  "your name is Aira from now on" (owner, 2026-11-22). Everything on this
///  page saves the moment it's tapped; there is no Save button to forget.
/// ─────────────────────────────────────────────────────────────────────────
class AssistantSettingsScreen extends StatefulWidget {
  const AssistantSettingsScreen({super.key});

  @override
  State<AssistantSettingsScreen> createState() =>
      _AssistantSettingsScreenState();
}

/// One icon colour per group, so the page reads in sections rather than
/// as a different colour on every row.
abstract final class _Tint {
  static Color get assistant => AppleColors.purple;
  static Color get appearance => AppleColors.teal;
  static Color get notify => AppleColors.orange;
  static Color get about => AppleColors.blue;
}

class _AssistantSettingsScreenState extends State<AssistantSettingsScreen> {
  String _voice = 'gleam';
  int? _ruleCount;
  bool _loading = true;

  /// The profile could not be fetched: the page shows what it has, with a
  /// line that says so and a Retry.
  bool _loadFailed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await LiveVoicePrefs.load();
    // The plan card fills in when the wallet answers; it does not hold up
    // the page.
    unawaited(WalletService.instance.load());
    // Side by side, not one after another: the tab opened on sequential
    // round-trips.
    final results = await Future.wait([
      ApiService.getJson('/profile/full'),
      ApiService.getJson('/profile/instructions'),
    ]);
    final p = results[0];
    final r = results[1];
    if (!mounted) return;
    setState(() {
      _loading = false;
      _loadFailed = p == null || r == null;
      final a = (p?['assistant'] as Map?) ?? {};
      final offered = AiConfigStore.instance.current.live.voices
          .map((v) => v.toLowerCase())
          .toSet();
      final chosen = LiveVoicePrefs.chosenVoice?.trim().toLowerCase();
      final profileVoice = (a['voice'] as String?)?.trim().toLowerCase();
      final configured =
          AiConfigStore.instance.current.live.voice.toLowerCase();
      _voice = [
        chosen,
        profileVoice,
        configured,
      ].whereType<String>().firstWhere(
            (v) => offered.contains(v),
            orElse: () => configured.isNotEmpty ? configured : 'marin',
          );
      // A failed fetch keeps the count already shown.
      if (r != null) _ruleCount = ((r['instructions'] as List?) ?? []).length;
    });
  }

  Future<void> _reloadRuleCount() async {
    final r = await ApiService.getJson('/profile/instructions');
    if (!mounted || r == null) return;
    setState(() => _ruleCount = ((r['instructions'] as List?) ?? []).length);
  }

  String _voiceName(String id) {
    if (id.isEmpty) return 'Default';
    return '${id[0].toUpperCase()}${id.substring(1)}';
  }

  Future<void> _pickVoice(String v) async {
    HapticFeedback.selectionClick();
    final prev = _voice;
    setState(() => _voice = v);
    // Saved on the phone and the server; the next conversation is in it.
    final why = await VoiceChoice.save(v);
    if (!mounted) return;
    if (why != null) {
      setState(() => _voice = prev);
      // The server explains a mismatch in a sentence the user can act on
      // — show THAT, not a generic failure.
      AppFeedback.show(why, context: context, tone: FeedbackTone.error);
      return;
    }
  }

  void _open(Widget page) => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => page));

  Widget get _chevron =>
      Icon(Icons.chevron_right_rounded, color: Neon.textDim, size: 18);

  /// The space between groups.
  static const double _gap = 28;

  @override
  Widget build(BuildContext context) {
    // As the You TAB it wears the same large title as Hub and Chat. Pushed
    // on its own (from Diagnostics) it keeps a normal app bar with a back
    // arrow.
    final pushed = ModalRoute.of(context)?.canPop ?? false;
    // UNDER THE SAME SKY (2026-09-30): as the You tab it is clear, so the
    // shell's sky shows through as it does on Hub; pushed, it brings its
    // own (NeonScaffold).
    final body = SafeArea(
      top: !pushed,
      bottom: false,
      child: _loading
          ? const NeonLoader.page(semanticLabel: 'Loading your settings')
          : ListView(
              // Clears the dock and the mic on every phone.
              padding: EdgeInsets.fromLTRB(
                  16, pushed ? 8 : 18, 16, Dock.clearance(context)),
              children: [
                if (!pushed) const LargeTitle('You'),
                if (_loadFailed) ...[
                  _LoadFailedBanner(onRetry: () {
                    setState(() => _loadFailed = false);
                    _load();
                  }),
                  const SizedBox(height: 16),
                ],

                // 1. WHO: you, on the page itself (no card).
                const _ProfileHeader(),
                const SizedBox(height: 20),

                // 2. YOUR ASSISTANT'S NAME AND YOUR PLAN, one short group.
                const _AssistantAndPlan(),
                const SizedBox(height: _gap),

                // 3. THE SWITCHES PEOPLE FLIP MOST, as plain switch rows.
                const GroupLabel('General'),
                const _QuickToggles(),
                const SizedBox(height: _gap),

                // 4. THE ASSISTANT: how it sounds, what it follows, what it
                // knows, and how it speaks for you. Values, not subtitles.
                const GroupLabel('Assistant'),
                GroupedCard(
                  dividerInset: 60,
                  children: [
                    AppleRow(
                      leading: IconTile(
                          Icons.graphic_eq_rounded, _Tint.assistant),
                      title: 'Voice',
                      value: _voiceName(_voice),
                      onTap: () async {
                        final picked = await Navigator.of(context).push<String>(
                          MaterialPageRoute(
                            builder: (_) =>
                                VoicePickerScreen(selectedId: _voice),
                          ),
                        );
                        if (picked != null && mounted) await _pickVoice(picked);
                      },
                    ),
                    AppleRow(
                      leading: IconTile(Icons.rule_rounded, _Tint.assistant),
                      title: 'Standing Rules',
                      value: _ruleCount == null
                          ? null
                          : _ruleCount == 0
                              ? 'None'
                              : '$_ruleCount',
                      onTap: () async {
                        await Navigator.of(context).push(MaterialPageRoute(
                            builder: (_) => const StandingRulesScreen()));
                        if (mounted) await _reloadRuleCount();
                      },
                    ),
                    AppleRow(
                      leading: IconTile(
                          Icons.psychology_outlined, _Tint.assistant),
                      title: 'Memories',
                      onTap: () => _open(const MemoryScreen()),
                    ),
                    AppleRow(
                      leading: IconTile(
                          Icons.face_retouching_natural_outlined,
                          _Tint.assistant),
                      title: 'Send Messages as You',
                      onTap: () => _open(const AvatarIdentityScreen()),
                    ),
                  ],
                ),
                const SizedBox(height: _gap),

                // 5. APPEARANCE. Dark Mode is under General above.
                const GroupLabel('Appearance'),
                GroupedCard(
                  dividerInset: 60,
                  children: [
                    AppleRow(
                      leading:
                          IconTile(Icons.palette_outlined, _Tint.appearance),
                      title: 'Theme Colour',
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ValueListenableBuilder<Color>(
                            valueListenable: AccentController.seed,
                            builder: (_, seed, __) => Container(
                              width: 16,
                              height: 16,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: seed,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          _chevron,
                        ],
                      ),
                      onTap: () => _open(const ThemeColourScreen()),
                    ),
                    // HOME-SCREEN WIDGETS (2026-11-08): the picker the app
                    // offers once on opening, for whoever said "Not now".
                    AppleRow(
                      leading:
                          IconTile(Icons.widgets_outlined, _Tint.appearance),
                      title: 'Home-Screen Widgets',
                      onTap: () => showWidgetPicker(context),
                    ),
                  ],
                ),
                const SizedBox(height: _gap),

                // 6. NOTIFICATIONS: which ones arrive, and the pop-ups and
                // floating mic over other apps, in one card.
                OverlaySection(
                  label: 'Notifications',
                  leading: [
                    AppleRow(
                      leading: IconTile(
                          Icons.notifications_none_rounded, _Tint.notify),
                      title: 'Notification Settings',
                      onTap: () => _open(const NotificationSettingsScreen()),
                    ),
                  ],
                ),

                // 7. PRIVACY & SECURITY: App Lock, help improve, export.
                const AppLockSection(extra: [ExportMyDataRow()]),
                const SizedBox(height: _gap),

                // 8. ABOUT.
                const GroupLabel('About'),
                GroupedCard(
                  dividerInset: 60,
                  children: [
                    if (AppUpdateService.enabled) const _CheckForUpdatesRow(),
                    AppleRow(
                      leading:
                          IconTile(Icons.help_outline_rounded, _Tint.about),
                      title: 'Help & Feedback',
                      onTap: () => HelpFeedbackSheet.show(context),
                    ),
                    _legalRow(Icons.shield_outlined, 'Privacy Policy',
                        '/legal/privacy'),
                    _legalRow(Icons.description_outlined, 'Terms & Conditions',
                        '/legal/terms'),
                  ],
                ),
                const SizedBox(height: _gap),

                // 9. ACCOUNT, last: profession, sign out, delete (in red).
                const AccountSection(),
                const _VersionFooter(),
              ],
            ),
    );
    // The quiet style (apple_kit.dart): flat groups, line icons, a solid
    // title, on this page only.
    final page = QuietSettings(child: body);
    if (pushed) {
      return NeonScaffold(appBar: appleAppBar(context, 'Settings'), body: page);
    }
    return Scaffold(backgroundColor: Colors.transparent, body: page);
  }

  Widget _legalRow(IconData icon, String label, String path) => AppleRow(
        leading: IconTile(icon, _Tint.about),
        title: label,
        trailing:
            Icon(Icons.north_east_rounded, size: 16, color: Neon.textDim),
        onTap: () async {
          // No browser (or a blocked one) used to make this row do nothing.
          final ok = await launchUrl(Uri.parse('${ApiService.baseUrl}$path'),
                  mode: LaunchMode.externalApplication)
              .catchError((_) => false);
          if (!ok) {
            AppFeedback.toast('Unable to open $label. Please try again.',
                tone: FeedbackTone.error);
          }
        },
      );
}

/// The profile or the rules did not load: say so, with a Retry, instead of
/// showing defaults as if they were the user's settings.
class _LoadFailedBanner extends StatelessWidget {
  const _LoadFailedBanner({required this.onRetry});
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => GroupedCard(
        children: [
          AppleRow(
            leading: Icon(Icons.cloud_off_rounded, color: Neon.error, size: 22),
            title: "Couldn't load your settings",
            subtitle: 'Some values may be out of date.',
            trailing: TextButton(onPressed: onRetry, child: const Text('Retry')),
          ),
        ],
      );
}

/// ─────────────────────────────────────────────────────────────────────────
///  PROFILE HEADER: the user's initial, name, and email or phone, on the
///  page itself; tap anywhere on it to change the name. Follows changes
///  made elsewhere.
/// ─────────────────────────────────────────────────────────────────────────
class _ProfileHeader extends StatelessWidget {
  const _ProfileHeader();

  Future<void> _editName(BuildContext context) async {
    final saved = await showAppSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (_) =>
          YourNameSheet(initial: AuthService.instance.user?.name ?? ''),
    );
    // The sheet saves through AuthService.applyName, which this header
    // listens to.
    if (saved != null) AppFeedback.toast('Your name has been saved.');
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AuthService.instance,
      builder: (_, __) {
        final user = AuthService.instance.user;
        final name = (user?.name ?? '').trim();
        final who = (user?.email?.isNotEmpty ?? false)
            ? user!.email!
            : (user?.phone ?? '');
        return Semantics(
          button: true,
          label: name.isEmpty
              ? 'Add your name'
              : 'Your name, $name. Tap to change.',
          excludeSemantics: true,
          child: InkWell(
            borderRadius: BorderRadius.circular(Neon.rMd),
            onTap: () {
              HapticFeedback.selectionClick();
              _editName(context);
            },
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
              child: Row(
                children: [
                  _Avatar(name.isEmpty ? who : name),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name.isEmpty ? 'Add your name' : name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: NeonType.manrope(22, FontWeight.w600)
                              .copyWith(
                                  color: Neon.textHi, letterSpacing: -0.4),
                        ),
                        if (who.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text(
                            who,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: NeonType.manrope(14, FontWeight.w400)
                                .copyWith(color: Neon.textLo),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Text(
                    'Edit',
                    style: NeonType.manrope(15, FontWeight.w500)
                        .copyWith(color: Neon.violet),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The user's initial on a plain raised disc with a hairline.
class _Avatar extends StatelessWidget {
  const _Avatar(this.from);
  final String from;

  @override
  Widget build(BuildContext context) {
    final t = from.trim();
    final initial = t.isEmpty ? '' : t.characters.first.toUpperCase();
    return Container(
      width: 60,
      height: 60,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Neon.surfaceHigh,
        border: Border.all(color: Neon.lineBright),
      ),
      child: initial.isEmpty
          ? Icon(Icons.person_outline_rounded, color: Neon.textLo, size: 28)
          : Text(
              initial,
              style: NeonType.manrope(24, FontWeight.w600)
                  .copyWith(color: Neon.textHi),
            ),
    );
  }
}

/// ─────────────────────────────────────────────────────────────────────────
///  THE ASSISTANT'S NAME AND YOUR PLAN, one group under the header.
///  Rename by hand here or by voice ("your name is Aira", owner,
///  2026-11-22). The plan row shows the plan and the credits left from
///  the wallet (GET /wallet); before it answers, or on a server without
///  one, it is a plain Wallet and Plans row.
/// ─────────────────────────────────────────────────────────────────────────
class _AssistantAndPlan extends StatelessWidget {
  const _AssistantAndPlan();

  Future<void> _rename(BuildContext context) async {
    final saved = await showAppSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _RenameSheet(),
    );
    if (saved != null) AppFeedback.toast('Your assistant is now called $saved.');
  }

  @override
  Widget build(BuildContext context) {
    return GroupedCard(
      dividerInset: 60,
      children: [
        ValueListenableBuilder<String>(
          valueListenable: AssistantIdentity.notifier,
          builder: (_, n, __) => AppleRow(
            leading: IconTile(Icons.auto_awesome_outlined, _Tint.assistant),
            title: 'Assistant Name',
            value: n,
            onTap: () => _rename(context),
          ),
        ),
        ValueListenableBuilder<WalletSummary?>(
          valueListenable: WalletService.instance.summary,
          builder: (context, s, __) {
            final live = s != null && s.enabled;
            final low = live && s.low;
            final free = live && s.planId == 'free';
            return AppleRow(
              leading: IconTile(Icons.workspace_premium_outlined,
                  AppleColors.purple),
              title: live ? '${s.planName} Plan' : 'Wallet and Plans',
              trailing: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.42),
                child: FittedBox(fit: BoxFit.scaleDown, child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (live)
                    Text(
                      _credits(s.total),
                      style: NeonType.manrope(15, FontWeight.w400).copyWith(
                          color: low ? AppleColors.orange : Neon.textLo),
                    ),
                  if (free) ...[
                    const SizedBox(width: 10),
                    Text(
                      'Upgrade',
                      style: NeonType.manrope(15, FontWeight.w500)
                          .copyWith(color: Neon.violet),
                    ),
                  ],
                  const SizedBox(width: 4),
                  Icon(Icons.chevron_right_rounded,
                      color: Neon.textDim, size: 18),
                ],
              ))),
              onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const WalletEntry())),
            );
          },
        ),
      ],
    );
  }

  static String _credits(int n) {
    final s = n.toString().replaceAllMapped(
        RegExp(r'(\d)(?=(\d{3})+$)'), (m) => '${m[1]},');
    return n == 1 ? '1 credit' : '$s credits';
  }
}

/// ─────────────────────────────────────────────────────────────────────────
///  GENERAL: Dark Mode, HD Voice and News on Home as plain switch rows.
///  HD Voice is a paid-plan feature (server, 2026-12-17): on the saver tier
///  the row shows a small "Pro" tag and opens the plans; turned on and then
///  refused (a 402), it says so under the title.
/// ─────────────────────────────────────────────────────────────────────────
class _QuickToggles extends StatelessWidget {
  const _QuickToggles();

  @override
  Widget build(BuildContext context) {
    return GroupedCard(
      dividerInset: 60,
      children: [
        ValueListenableBuilder<ThemeMode3>(
          valueListenable: ThemeController.mode,
          builder: (_, mode, __) {
            final dark = mode == ThemeMode3.dark;
            return AppleRow(
              leading: IconTile(Icons.dark_mode_outlined, _Tint.appearance),
              title: 'Dark Mode',
              trailing: Switch(
                value: dark,
                onChanged: (v) {
                  HapticFeedback.selectionClick();
                  ThemeController.setMode(
                      v ? ThemeMode3.dark : ThemeMode3.light);
                },
              ),
            );
          },
        ),
        ListenableBuilder(
          listenable: Listenable.merge([HdVoice.notifier, HdVoice.refusedAt]),
          builder: (context, __) {
            final allowed = AiConfigStore.instance.current.hdVoiceAllowed;
            final hd = allowed && HdVoice.on;
            final refused = hd && HdVoice.refusedRecently;
            void plans() => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const WalletEntry()));
            if (!allowed) {
              return AppleRow(
                leading: IconTile(Icons.hd_outlined, _Tint.assistant),
                title: 'HD Voice',
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const _ProTag(),
                    const SizedBox(width: 4),
                    Icon(Icons.chevron_right_rounded,
                        color: Neon.textDim, size: 18),
                  ],
                ),
                onTap: plans,
              );
            }
            return AppleRow(
              leading: IconTile(Icons.hd_outlined, _Tint.assistant),
              title: 'HD Voice',
              subtitle: refused ? 'Needs a paid plan' : null,
              trailing: Switch(
                value: hd && !refused,
                onChanged: (v) {
                  HapticFeedback.selectionClick();
                  if (refused) {
                    plans();
                    return;
                  }
                  HdVoice.set(v);
                },
              ),
            );
          },
        ),
        // Home's headlines (2026-09-30).
        ValueListenableBuilder<bool>(
          valueListenable: HomeMemory.instance.newsOn,
          builder: (_, on, __) => AppleRow(
            leading: IconTile(Icons.newspaper_outlined, _Tint.appearance),
            title: 'News on Home',
            trailing: Switch(
              value: on,
              onChanged: (v) {
                HapticFeedback.selectionClick();
                HomeMemory.instance.setNewsOn(v);
              },
            ),
          ),
        ),
      ],
    );
  }
}

/// A small outlined "Pro" tag: a paid-plan feature, said calmly.
class _ProTag extends StatelessWidget {
  const _ProTag();

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: Neon.lineBright),
        ),
        child: Text(
          'PRO',
          style: NeonType.manrope(11, FontWeight.w600)
              .copyWith(color: Neon.textLo, letterSpacing: 0.6),
        ),
      );
}

/// The app's name and build, quietly, at the foot of the page.
class _VersionFooter extends StatefulWidget {
  const _VersionFooter();

  @override
  State<_VersionFooter> createState() => _VersionFooterState();
}

class _VersionFooterState extends State<_VersionFooter> {
  late final Future<int> _build = AppUpdateService.runningBuild();

  @override
  Widget build(BuildContext context) => FutureBuilder<int>(
        future: _build,
        builder: (_, snap) => Padding(
          padding: const EdgeInsets.only(top: 24),
          child: Text(
            (snap.data ?? 0) > 0
                ? 'MyAssistant · Build ${snap.data}'
                : 'MyAssistant',
            textAlign: TextAlign.center,
            style: TextStyle(color: Neon.textLo, fontSize: NeonType.caption),
          ),
        ),
      );
}

/// Type the assistant's new name. Saved to the profile (the same route the
/// first-run naming uses); a name the server refuses — say, a male name on
/// a female voice — comes back with its own sentence, shown under the field.
class _RenameSheet extends StatefulWidget {
  const _RenameSheet();

  @override
  State<_RenameSheet> createState() => _RenameSheetState();
}

class _RenameSheetState extends State<_RenameSheet> {
  late final _name = TextEditingController(
      text: AssistantIdentity.name == AssistantIdentity.fallback ? '' : AssistantIdentity.name);
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  String? get _problem {
    final n = _name.text.trim();
    if (n.isEmpty) return null;
    if (n.length > 24) return 'Please keep the name to 24 characters or fewer.';
    if (!RegExp(r"^[\p{L}\p{M}][\p{L}\p{M} .'-]*$", unicode: true).hasMatch(n)) {
      return 'Please use letters only.';
    }
    return null;
  }

  Future<void> _save() async {
    final n = _name.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (n.isEmpty || _problem != null || _busy) return;
    if (n == AssistantIdentity.name) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final r = await ApiService.sendJson('/profile/assistant', method: 'PUT', body: {'name': n});
    if (!mounted) return;
    if (r == null || r['rejected'] == true) {
      setState(() {
        _busy = false;
        _error = (r?['message'] as String?) ??
            'Unable to save the name. Check your connection and try again.';
      });
      return;
    }
    await AssistantIdentity.set(n);
    unawaited(AssistantEngine.instance.nameChanged());
    HapticFeedback.lightImpact();
    if (mounted) Navigator.pop(context, n);
  }

  @override
  Widget build(BuildContext context) {
    final problem = _problem;
    final n = _name.text.trim();
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 8, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Rename Your Assistant',
                style: NeonType.manrope(19, FontWeight.w800).copyWith(color: Neon.textHi)),
            const SizedBox(height: 6),
            Text('This is the name your assistant answers to and uses everywhere in the app.',
                style: NeonType.manrope(14, FontWeight.w500).copyWith(color: Neon.textLo, height: 1.4)),
            const SizedBox(height: 16),
            TextField(
              controller: _name,
              autofocus: true,
              maxLength: 24,
              textCapitalization: TextCapitalization.words,
              textInputAction: TextInputAction.done,
              onChanged: (_) => setState(() => _error = null),
              onSubmitted: (_) => _save(),
              style: NeonType.manrope(17, FontWeight.w700).copyWith(color: Neon.textHi),
              decoration: InputDecoration(
                hintText: 'For example, Asha',
                counterText: '',
                filled: true,
                fillColor: Neon.surfaceHigh,
                errorText: problem ?? _error,
                errorMaxLines: 3,
                prefixIcon: Icon(Icons.auto_awesome_rounded, color: Neon.violet, size: 20),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
              ),
            ),
            const SizedBox(height: 16),
            ApplePrimaryButton(
              label: _busy ? 'Saving…' : 'Save Name',
              icon: Icons.check_rounded,
              onPressed: n.isEmpty || problem != null || _busy ? null : _save,
            ),
          ],
        ),
      ),
    );
  }
}

/// CHECK FOR UPDATES (owner, 2026-11-23): the in-app updater on demand.
/// A newer build opens the update sheet (download with progress, then
/// install); otherwise one line says this build is the latest. Updates
/// also arrive on their own, quietly (AppUpdateService).
class _CheckForUpdatesRow extends StatefulWidget {
  const _CheckForUpdatesRow();

  @override
  State<_CheckForUpdatesRow> createState() => _CheckForUpdatesRowState();
}

class _CheckForUpdatesRowState extends State<_CheckForUpdatesRow> {
  int _build = 0;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    AppUpdateService.runningBuild().then((b) {
      if (mounted) setState(() => _build = b);
    });
  }

  Future<void> _check() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final latest = await AppUpdateService.instance.publishedBuild();
      if (!mounted) return;
      final verdict = AppUpdateService.checkVerdict(latest, _build);
      if (verdict != null) {
        AppFeedback.toast(verdict,
            tone: latest == null ? FeedbackTone.error : FeedbackTone.success);
        return;
      }
      await AppUpdateService.instance
          .check(context, force: true, userAsked: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AppleRow(
        leading: IconTile(Icons.system_update_outlined, _Tint.about),
        title: 'Check for Updates',
        value: _busy
            ? 'Checking…'
            : _build > 0
                ? 'Build $_build'
                : null,
        onTap: _check,
      );
}

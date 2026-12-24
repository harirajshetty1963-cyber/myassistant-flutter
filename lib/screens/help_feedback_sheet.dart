import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../design/neon_tokens.dart';
import '../services/api_service.dart';
import '../services/app_feedback.dart';
import '../widgets/glow_cta.dart';

/// HELP & FEEDBACK (product audit 2026-11-21): users had no way to report a
/// problem or say which build they run. What they write goes to the same
/// Feedback inbox the admin panel shows (POST /feedback), with the build.
class HelpFeedbackSheet extends StatefulWidget {
  const HelpFeedbackSheet({super.key, this.about});

  /// What the assistant made that is being reported, or null for general
  /// feedback.
  final String? about;

  /// Reports something the assistant made (2026-12-24). Google Play asks for
  /// this in the app, next to the content.
  static Future<void> reportAi(BuildContext context, String about) => show(context, about: about);

  static Future<void> show(BuildContext context, {String? about}) => showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Neon.surface,
        shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
        builder: (_) => HelpFeedbackSheet(about: about),
      );

  @override
  State<HelpFeedbackSheet> createState() => _HelpFeedbackSheetState();
}

class _HelpFeedbackSheetState extends State<HelpFeedbackSheet> {
  final _text = TextEditingController();
  late String _kind = widget.about == null ? 'bug' : 'ai_content';
  String? _reason;
  bool _busy = false;
  String _version = '';
  int _build = 0;

  static const _kinds = [
    ('bug', 'Report a Problem', Icons.bug_report_rounded),
    ('feature', 'Suggest an Idea', Icons.lightbulb_rounded),
    ('ai_content', 'Report AI Content', Icons.flag_rounded),
    ('praise', 'Something Works Well', Icons.favorite_rounded),
  ];

  static const _reasons = [
    'Offensive or Hateful',
    'Sexual Content',
    'Violent or Dangerous',
    'False or Misleading',
    'Shows a Real Person',
    'Something Else',
  ];

  @override
  void initState() {
    super.initState();
    PackageInfo.fromPlatform().then((i) {
      if (!mounted) return;
      setState(() {
        _version = i.version;
        _build = int.tryParse(i.buildNumber) ?? 0;
      });
    }).catchError((_) {});
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  static String _short(String s, int max) => s.length > max ? '${s.substring(0, max - 3)}...' : s;

  Future<void> _send() async {
    final words = _text.text.trim();
    final reporting = _kind == 'ai_content';
    if (reporting && _reason == null) {
      AppFeedback.show('Please choose a reason.', context: context);
      return;
    }
    if (!reporting && words.length < 4) {
      AppFeedback.show('Please describe it in a few words.', context: context);
      return;
    }
    setState(() => _busy = true);
    HapticFeedback.lightImpact();
    final r = await ApiService.postJson('/feedback', {
      'kind': _kind,
      'summary': reporting
          ? _short('AI content: $_reason${widget.about == null ? '' : ' (${widget.about})'}', 280)
          : _short(words, 280),
      'details': words,
      'appBuild': _build,
    });
    if (!mounted) return;
    setState(() => _busy = false);
    if (r == null) {
      AppFeedback.show('Unable to send your feedback. Please try again.', context: context);
      return;
    }
    Navigator.of(context).pop();
    AppFeedback.show(reporting
        ? 'Thank you. The team will review this content.'
        : 'Thank you. Your feedback has been sent to the team.');
  }

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: inset),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                      color: Neon.textLo.withValues(alpha: 0.4),
                      borderRadius: BorderRadius.circular(4)),
                ),
              ),
              const SizedBox(height: 16),
              Row(children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    gradient: LinearGradient(
                      colors: [Neon.violet, Neon.accentC],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    boxShadow: [
                      BoxShadow(color: Neon.violet.withValues(alpha: 0.35), blurRadius: 16),
                    ],
                  ),
                  child: const Icon(Icons.support_agent_rounded, color: Colors.white, size: 24),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(widget.about == null ? 'Help & Feedback' : 'Report AI Content',
                        style: NeonType.manrope(19, FontWeight.w800).copyWith(color: Neon.textHi)),
                    const SizedBox(height: 2),
                    Text('The team reads every message.',
                        style: NeonType.manrope(13, FontWeight.w500).copyWith(color: Neon.textLo)),
                  ]),
                ),
              ]),
              const SizedBox(height: 18),
              if (widget.about == null)
                Wrap(spacing: 8, runSpacing: 8, children: [
                for (final k in _kinds)
                  ChoiceChip(
                    selected: _kind == k.$1,
                    onSelected: (_) => setState(() => _kind = k.$1),
                    avatar: Icon(k.$3, size: 17, color: _kind == k.$1 ? Neon.violet : Neon.textLo),
                    label: Text(k.$2),
                  ),
              ]),
              if (_kind == 'ai_content') ...[
                const SizedBox(height: 14),
                Text('What is wrong with it?',
                    style: NeonType.manrope(14, FontWeight.w700).copyWith(color: Neon.textHi)),
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final r in _reasons)
                    ChoiceChip(
                      selected: _reason == r,
                      onSelected: (_) => setState(() => _reason = r),
                      label: Text(r),
                    ),
                ]),
              ],
              const SizedBox(height: 14),
              TextField(
                controller: _text,
                minLines: 4,
                maxLines: 8,
                maxLength: 2000,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  hintText: _kind == 'ai_content'
                      ? 'Add details (optional).'
                      : _kind == 'bug'
                      ? 'What happened, and what did you expect?'
                      : 'Tell the team what you have in mind.',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
              const SizedBox(height: 8),
              GlowCta(
                label: _kind == 'ai_content' ? 'Send Report' : 'Send Feedback',
                icon: Icons.send_rounded,
                busy: _busy,
                busyLabel: 'Sending',
                onPressed: _busy ? null : _send,
              ),
              const SizedBox(height: 12),
              if (_version.isNotEmpty)
                Text('MyAssistant $_version (build $_build)',
                    textAlign: TextAlign.center,
                    style: NeonType.manrope(12, FontWeight.w500).copyWith(color: Neon.textDim)),
            ],
          ),
        ),
      ),
    );
  }
}

/// THE OFFLINE HELPER (owner, 2026-12-15): when the assistant's AI cannot
/// answer — no internet, or the AI service is out of credits — the phone
/// still does what it can by itself, with no network and at no cost:
///
///   • "open Swiggy" (or any app named) opens that app;
///   • "remind me to call Ravi at 5 pm" sets the reminder and confirms it;
///   • "set an alarm for 6 am", "set a timer for 10 minutes";
///   • "turn on the torch" / "turn off the flashlight";
///   • "what time is it", "what is the date today";
///   • "what is 25 times 4" — simple sums.
///
/// Anything else gets one honest line: offline → connect to the internet;
/// otherwise → please try again a little later (never "recharge"). The words are matched by plain
/// rules (no model), in English, with the common Hindi and Kannada words
/// for "open" and "remind".
library;

import '../core/log.dart';

class OfflineActions {
  const OfflineActions({
    required this.openApp,
    this.openStore,
    required this.addReminder,
    required this.setAlarm,
    required this.setTimer,
    required this.torch,
  });

  /// Opens the app called [name]; false when it is not on the phone.
  final Future<bool> Function(String name) openApp;

  /// Opens [name]'s Play Store page (owner, 2026-09-23: "open X" for an
  /// app that is not installed goes to the store, never a dead end).
  final Future<bool> Function(String name)? openStore;

  /// Saves a reminder for [at]; false when it could not be saved.
  final Future<bool> Function(String text, DateTime at) addReminder;
  final Future<bool> Function(int hour, int minute) setAlarm;
  final Future<bool> Function(Duration length) setTimer;
  final Future<bool> Function(bool on) torch;
}

/// Why the AI could not answer, which decides the last line.
enum OfflineReason {
  offline,

  /// The user's own wallet is empty (the server's 402).
  walletEmpty,

  /// Our AI service cannot answer (its credits are gone, or it is down).
  unavailable,

  /// A failure whose cause is unclear: the phone still does what it can,
  /// and otherwise the usual error stands.
  unknown,
}

class OfflineHelper {
  OfflineHelper(this.actions, {DateTime Function()? now}) : _now = now ?? DateTime.now;

  final OfflineActions actions;
  final DateTime Function() _now;

  static const offlineLine =
      'I am offline right now. I can still open apps, set reminders, alarms and timers, '
      'tell the time and do quick sums. Please connect to the internet for anything else.';
  static const laterLine =
      'I am unable to answer that right now. I can still open apps, set reminders, alarms and timers, '
      'tell the time and do quick sums. Please try again a little later for anything else.';

  /// Apps people name most, as said → as the phone labels them.
  static const knownApps = <String, String>{
    'swiggy': 'Swiggy', 'zomato': 'Zomato', 'uber': 'Uber', 'ola': 'Ola', 'rapido': 'Rapido',
    'whatsapp': 'WhatsApp', 'whats app': 'WhatsApp', 'youtube': 'YouTube', 'instagram': 'Instagram',
    'facebook': 'Facebook', 'telegram': 'Telegram', 'snapchat': 'Snapchat', 'twitter': 'X',
    'gpay': 'Google Pay', 'google pay': 'Google Pay', 'phonepe': 'PhonePe', 'phone pe': 'PhonePe',
    'paytm': 'Paytm', 'amazon': 'Amazon', 'flipkart': 'Flipkart', 'myntra': 'Myntra',
    'blinkit': 'Blinkit', 'zepto': 'Zepto', 'bigbasket': 'BigBasket', 'irctc': 'IRCTC',
    'google maps': 'Maps', 'maps': 'Maps', 'gmail': 'Gmail', 'chrome': 'Chrome', 'spotify': 'Spotify',
    'netflix': 'Netflix', 'hotstar': 'Hotstar', 'camera': 'Camera', 'gallery': 'Gallery',
    'photos': 'Photos', 'calculator': 'Calculator', 'calendar': 'Calendar', 'clock': 'Clock',
    'settings': 'Settings', 'contacts': 'Contacts', 'phone': 'Phone', 'messages': 'Messages',
    'play store': 'Play Store', 'truecaller': 'Truecaller', 'linkedin': 'LinkedIn',
    'insta': 'Instagram', 'fb': 'Facebook', 'yt': 'YouTube', 'youtube music': 'YouTube Music',
    'yt music': 'YouTube Music', 'google': 'Google', 'files': 'My Files', 'whats': 'WhatsApp', 'whatsapp app': 'WhatsApp',
  };

  /// The reply, having done what was asked; null only for [OfflineReason.unknown]
  /// when the phone cannot do it alone.
  Future<String?> answer(String words, OfflineReason reason) async =>
      await tryAnswer(words) ??
      switch (reason) {
        OfflineReason.offline => offlineLine,
        // Never "recharge your wallet" (owner, 2026-12-21).
        OfflineReason.walletEmpty => laterLine,
        OfflineReason.unavailable => laterLine,
        OfflineReason.unknown => null,
      };

  /// The reply when the words are something the phone can do alone; null otherwise.
  Future<String?> tryAnswer(String words) async {
    final t = _norm(words);
    if (t.isEmpty) return null;
    return await _reminder(t, words) ??
        await _alarm(t) ??
        await _timer(t) ??
        await _torch(t) ??
        _clock(t) ??
        _sum(t) ??
        await _open(t);
  }

  static String _norm(String s) => s
      .toLowerCase()
      .replaceAll(RegExp(r"[’']"), "'")
      .replaceAll(RegExp(r'[,!?]+|\.(?!\d)'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  // ------------------------------------------------------------ open an app

  static final _openWords = RegExp(
      r'^(?:please |can you |could you |hey )?(?:open|launch|start|run|show me|go to|kholo|khol do|tere|open maadi|open madi)\s+(?:the |my )?(.+?)(?:\s+app(?:lication)?)?(?:\s+(?:please|kholo|khol do|maadi|madi))?$');
  static final _openAfter = RegExp(r'^(.+?)\s+(?:open karo|kholo|khol do|open maadi|open madi|tere)$');

  static final _question = RegExp(
      r"^(?:what|which|who|whose|when|where|why|how|is|are|was|were|do|does|did|should|tell me|explain|kya|kaun|kaise|kyun)\b");
  static const _everyday = {
    'maps', 'camera', 'gallery', 'photos', 'calculator', 'calendar', 'clock',
    'settings', 'contacts', 'phone', 'messages', 'google', 'files', 'whats', 'fb', 'yt',
  };

  Future<String?> _open(String t) async {
    var name = (_openWords.firstMatch(t) ?? _openAfter.firstMatch(t))?.group(1)?.trim();
    // The app named anywhere in what was said ("order food on Swiggy"). Not
    // in a question, and not a name that is also an everyday word: "which
    // phone is best" used to open the dialler (2026-12-24).
    if (name == null && !_question.hasMatch(t)) {
      for (final k in knownApps.keys.where((k) => !_everyday.contains(k))) {
        if (RegExp('\\b${RegExp.escape(k)}\\b').hasMatch(t)) {
          name = k;
          break;
        }
      }
    }
    if (name == null || name.isEmpty) return null;
    name = _appIn(name);
    final label = knownApps[name] ?? knownApps[name.replaceAll(' ', '')] ?? _title(name);
    final ok = await actions.openApp(label).catchError((Object _) => false);
    AppLog.add('offline', 'open $label: ${ok ? 'opened' : 'not found'}');
    if (ok) return 'Opening $label.';
    final store = actions.openStore;
    if (store != null && await store(label).catchError((Object _) => false)) {
      return '$label is not installed. I have opened it in the Play Store.';
    }
    return 'I could not find $label on this phone.';
  }

  /// The app in what followed "open": a known app named anywhere in it wins
  /// ("YouTube and play songs" → youtube, "you tube" → youtube); otherwise the
  /// words before "and/then/to/for/on" ("Ravi's app and call" → ravi's app).
  static String _appIn(String said) {
    final collapsed = said.replaceAll(' ', '');
    for (final k in knownApps.keys) {
      if (said == k || collapsed == k.replaceAll(' ', '')) return k;
    }
    final longestFirst = knownApps.keys.toList()..sort((a, b) => b.length.compareTo(a.length));
    for (final k in longestFirst) {
      if (RegExp('\\b${RegExp.escape(k)}\\b').hasMatch(said)) return k;
    }
    for (final k in longestFirst.where((k) => !k.contains(' ') && k.length > 5)) {
      if (collapsed.contains(k)) return k;
    }
    return said.split(RegExp(r'\s+(?:and|then|to|for|on|so)\s+')).first.trim();
  }

  static String _title(String s) =>
      s.split(' ').where((w) => w.isNotEmpty).map((w) => w[0].toUpperCase() + w.substring(1)).join(' ');

  // ------------------------------------------------------------ time words


  /// "at 5 pm", "at 17:30", "in 10 minutes", "tomorrow at 9 am", "tonight at 9".
  DateTime? _when(String t) {
    final now = _now();
    final inMatch = RegExp(r'\bin (\d+|an?|one|half an?) (minute|minutes|min|mins|hour|hours|hr|hrs)\b').firstMatch(t);
    if (inMatch != null) {
      final n = _count(inMatch.group(1)!);
      final unit = inMatch.group(2)!;
      if (inMatch.group(1)!.startsWith('half')) return now.add(const Duration(minutes: 30));
      return now.add(unit.startsWith('h') ? Duration(hours: n) : Duration(minutes: n));
    }
    // A time with am or pm first, then "at 5"; "for 2" last, because it is
    // as often a number of people ("a table for 2 at 8 pm").
    final m = RegExp(r'\b(\d{1,2})(?:[:.](\d{2}))?\s*(am|pm|a m|p m)\b').firstMatch(t) ??
        RegExp(r'\b(?:at|by)\s+(\d{1,2})(?:[:.](\d{2}))?()\b').firstMatch(t) ??
        RegExp(r'\bfor\s+(\d{1,2})(?:[:.](\d{2}))?()\b').firstMatch(t);
    if (m == null) return null;
    var hour = int.parse(m.group(1)!);
    final minute = int.tryParse(m.group(2) ?? '') ?? 0;
    final ampm = (m.group(3) ?? '').replaceAll(' ', '');
    if (hour > 23 || minute > 59) return null;
    if (ampm == 'pm' && hour < 12) hour += 12;
    if (ampm == 'am' && hour == 12) hour = 0;
    final evening = RegExp(r'\b(tonight|evening|night)\b').hasMatch(t);
    if (ampm.isEmpty && evening && hour < 12) hour += 12;
    var at = DateTime(now.year, now.month, now.day, hour, minute);
    if (RegExp(r'\bday after tomorrow\b').hasMatch(t)) {
      return DateTime(now.year, now.month, now.day + 2, hour, minute);
    }
    final named = _weekday.firstMatch(t);
    if (named != null) {
      // The coming one: today only when the time is still ahead.
      final day = _days.indexWhere((d) => d.toLowerCase() == named.group(1)) + 1;
      final ahead = (day - now.weekday) % 7;
      at = DateTime(now.year, now.month, now.day + ahead, hour, minute);
      return at.isAfter(now) ? at : DateTime(now.year, now.month, now.day + 7, hour, minute);
    }
    final tomorrow = RegExp(r'\btomorrow\b').hasMatch(t);
    if (tomorrow) {
      at = at.add(const Duration(days: 1));
    } else if (!at.isAfter(now)) {
      // "at 5" said at 6 pm with no am/pm means 5 pm only if still ahead.
      if (ampm.isEmpty && hour < 12 && DateTime(now.year, now.month, now.day, hour + 12, minute).isAfter(now)) {
        at = DateTime(now.year, now.month, now.day, hour + 12, minute);
      } else {
        at = at.add(const Duration(days: 1));
      }
    }
    return at;
  }

  static final _weekday = RegExp(
      r'\b(?:on |this |next |coming )?(monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b');

  /// A repeat or a calendar date, which these plain rules cannot set. Said
  /// so, instead of a reminder on the wrong day.
  static final _beyond = RegExp(
      r'\b(?:every|everyday|daily|weekly|monthly|yearly|weekdays?|weekends?|next (?:week|month|year)|'
      r'january|february|march|april|june|july|august|september|october|november|december|'
      r'jan|feb|mar|apr|jun|jul|aug|sept?|oct|nov|dec|may \d{1,2}|\d{1,2}(?:st|nd|rd|th)?(?: of)? may|'
      r'\d{1,2}(?:st|nd|rd|th)|\d{1,2}/\d{1,2})\b');
  static const beyondLine =
      'I can only set reminders for today, tomorrow or a day of the coming week right now. '
      'Please try again a little later for a date or a repeating reminder.';

  static int _count(String s) => switch (s) { 'a' || 'an' || 'one' => 1, _ => int.tryParse(s) ?? 1 };

  String _spokenTime(DateTime at) {
    final now = _now();
    final h = at.hour % 12 == 0 ? 12 : at.hour % 12;
    final mm = at.minute.toString().padLeft(2, '0');
    final clock = '$h:$mm ${at.hour < 12 ? 'AM' : 'PM'}';
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(at.year, at.month, at.day).difference(today).inDays;
    return day == 0
        ? '$clock today'
        : day == 1
            ? '$clock tomorrow'
            : '$clock on ${_days[at.weekday - 1]}, ${at.day} ${_months[at.month - 1]}';
  }

  // ------------------------------------------------------------ reminders

  static final _remindWords = RegExp(
      r'^(?:please |can you |could you )?(?:remind me|set (?:a |an )?reminder|add (?:a )?reminder|create (?:a )?reminder|yaad dilana|yaad dila do|nenapisu|nenapu maadi)\b');

  Future<String?> _reminder(String t, String original) async {
    if (!_remindWords.hasMatch(t) && !t.contains('remind me')) return null;
    if (_beyond.hasMatch(t)) return beyondLine;
    final at = _when(t);
    var what = t
        .replaceFirst(_remindWords, '')
        .replaceAll(RegExp(r'\b(?:in \d+|in an?|in one|in half an?) (?:minute|minutes|min|mins|hour|hours|hr|hrs)\b'), '')
        .replaceAll(RegExp(r'\b(?:at|by|for)\s+\d{1,2}(?:[:.]\d{2})?\s*(?:am|pm|a m|p m)\b'), '')
        .replaceAll(RegExp(r'\b(?:at|by)\s+\d{1,2}(?:[:.]\d{2})?\b'), '')
        .replaceAll(RegExp(r'\b\d{1,2}(?:[:.]\d{2})?\s*(?:am|pm|a m|p m)\b'), '')
        .replaceAll(RegExp(r'\b(?:today|day after tomorrow|tomorrow|tonight|this evening|in the evening|in the morning)\b'), '')
        .replaceAll(_weekday, '')
        .replaceFirst(RegExp(r'^\s*(?:to|for|about|that)\s+'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (what.isEmpty) what = 'Reminder';
    // The words as they were said, capitals kept ("call Ravi").
    final from = _norm(original.replaceAll(RegExp(r'\s+'), ' ')).indexOf(what);
    final asSaid = original.replaceAll(RegExp(r'[,!?]+'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    if (from >= 0 && from + what.length <= asSaid.length && asSaid.toLowerCase().substring(from, from + what.length) == what) {
      what = asSaid.substring(from, from + what.length);
    }
    what = what[0].toUpperCase() + what.substring(1);
    if (at == null) {
      return 'Please tell me the time as well, for example: remind me to call Ravi at 5 pm.';
    }
    final ok = await actions.addReminder(what, at).catchError((Object _) => false);
    return ok
        ? 'I have set a reminder: ${_lowerFirst(what)}, at ${_spokenTime(at)}.'
        : 'I could not set the reminder. Please try again.';
  }

  static String _lowerFirst(String s) =>
      s.length > 1 && s[1] == s[1].toUpperCase() && s[1] != s[1].toLowerCase()
          ? s // "ATM", keep as it is
          : s.isEmpty
              ? s
              : s[0].toLowerCase() + s.substring(1);

  // ------------------------------------------------------------ alarm, timer, torch

  Future<String?> _alarm(String t) async {
    if (!RegExp(r'\b(?:set (?:an |the )?alarm|wake me(?: up)?|alarm (?:for|at))\b').hasMatch(t)) return null;
    final at = _when(t);
    // The phone's clock takes a time, not a day.
    if (_beyond.hasMatch(t) || (at != null && at.difference(_now()) > const Duration(hours: 24))) {
      return 'I can only set an alarm for the next 24 hours right now. Please try again a little later for another day.';
    }
    if (at == null) return 'Please tell me the time for the alarm, for example: set an alarm for 6 am.';
    final ok = await actions.setAlarm(at.hour, at.minute).catchError((Object _) => false);
    return ok ? 'Your alarm is set for ${_spokenTime(at)}.' : 'I could not open the clock to set the alarm.';
  }

  Future<String?> _timer(String t) async {
    final m = RegExp(r'\b(?:set (?:a |the )?)?timer (?:for )?(\d+|an?|one) (second|seconds|sec|secs|minute|minutes|min|mins|hour|hours)\b')
            .firstMatch(t) ??
        RegExp(r'\b(\d+|an?|one) (second|seconds|sec|secs|minute|minutes|min|mins|hour|hours) timer\b').firstMatch(t);
    if (m == null) return null;
    final n = _count(m.group(1)!);
    final unit = m.group(2)!;
    final length = unit.startsWith('s')
        ? Duration(seconds: n)
        : unit.startsWith('h')
            ? Duration(hours: n)
            : Duration(minutes: n);
    final ok = await actions.setTimer(length).catchError((Object _) => false);
    final what = '$n ${unit.startsWith('s') ? 'second' : unit.startsWith('h') ? 'hour' : 'minute'}${n == 1 ? '' : 's'}';
    return ok ? 'Your timer is set for $what.' : 'I could not open the clock to set the timer.';
  }

  Future<String?> _torch(String t) async {
    if (!RegExp(r'\b(?:torch|flashlight|flash light)\b').hasMatch(t)) return null;
    final on = !RegExp(r'\b(?:off|band|stop|disable)\b').hasMatch(t);
    final ok = await actions.torch(on).catchError((Object _) => false);
    return ok ? 'The torch is ${on ? 'on' : 'off'}.' : 'I could not switch the torch.';
  }

  // ------------------------------------------------------------ time, date, sums

  static const _days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
  static const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August',
      'September', 'October', 'November', 'December'];

  String? _clock(String t) {
    final now = _now();
    if (RegExp(r"\b(?:what(?:'s| is)? the time|what time is it|time now|current time|tell me the time|time kya hai|samaya eshtu)\b").hasMatch(t)) {
      final h = now.hour % 12 == 0 ? 12 : now.hour % 12;
      return 'It is $h:${now.minute.toString().padLeft(2, '0')} ${now.hour < 12 ? 'AM' : 'PM'}.';
    }
    if (RegExp(r"\b(?:what(?:'s| is)? (?:the |today's )?date|what day is (?:it|today)|today's date|which day is today)\b").hasMatch(t)) {
      return 'Today is ${_days[now.weekday - 1]}, ${now.day} ${_months[now.month - 1]} ${now.year}.';
    }
    return null;
  }

  static final _sumRe = RegExp(
      r'^(?:what is |what\x27s |calculate |how much is )?(-?\d+(?:\.\d+)?)\s*(\+|plus|-|minus|x|\*|times|into|multiplied by|/|divided by|by)\s*(-?\d+(?:\.\d+)?)$');

  String? _sum(String t) {
    final m = _sumRe.firstMatch(t);
    if (m == null) return null;
    final a = double.parse(m.group(1)!), b = double.parse(m.group(3)!);
    final op = m.group(2)!;
    double r;
    if (op == '+' || op == 'plus') {
      r = a + b;
    } else if (op == '-' || op == 'minus') {
      r = a - b;
    } else if (op == '/' || op == 'divided by' || op == 'by') {
      if (b == 0) return 'A number cannot be divided by zero.';
      r = a / b;
    } else {
      r = a * b;
    }
    final shown = r == r.roundToDouble() ? r.toInt().toString() : r.toStringAsFixed(2);
    return 'That is $shown.';
  }
}

import 'package:flutter/widgets.dart';

/// For a filled button with a colour of its own. The app's theme paints its
/// violet-to-pink fill over every FilledButton, whatever backgroundColor
/// says: the white "Done" on Home's violet card came out violet on violet,
/// and WhatsApp's green button was not green (2026-12-25).
///
///   FilledButton.styleFrom(backgroundColor: green, backgroundBuilder: ownFill)
Widget ownFill(BuildContext context, Set<WidgetState> states, Widget? child) => child ?? const SizedBox.shrink();

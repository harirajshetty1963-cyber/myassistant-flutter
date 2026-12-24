// EVERY SCREEN ON A SMALL PHONE WITH LARGE TEXT (2026-12-25): 320 x 640 with
// text at 1.4 times. Nothing may overflow while a screen loads or when the
// server cannot be reached, in the light or the dark theme.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myassistant/features/cashback/cashback_screen.dart';
import 'package:myassistant/features/draft/draft_pad.dart';
import 'package:myassistant/features/home/buses_screen.dart';
import 'package:myassistant/features/home/flights_screen.dart';
import 'package:myassistant/features/home/hotels_screen.dart';
import 'package:myassistant/features/home/services_screen.dart';
import 'package:myassistant/features/jyotish/jyotish_screen.dart';
import 'package:myassistant/features/premium/premium_screen.dart';
import 'package:myassistant/features/pricecompare/airline_widgets.dart';
import 'package:myassistant/features/pricecompare/hotel_search_screen.dart';
import 'package:myassistant/features/pricecompare/price_compare_screen.dart';
import 'package:myassistant/features/pricecompare/product_screens.dart';
import 'package:myassistant/features/shopping/shopping_list_screen.dart';
import 'package:myassistant/features/wallet/wallet_screen.dart';
import 'package:myassistant/screens/assistant_settings_screen.dart';
import 'package:myassistant/screens/auth/assistant_setup_screen.dart';
import 'package:myassistant/screens/auth/auth_screen.dart';
import 'package:myassistant/screens/auth/permissions_screen.dart';
import 'package:myassistant/screens/auth/phone_verify_screen.dart';
import 'package:myassistant/screens/auth/photo_step_screen.dart';
import 'package:myassistant/screens/auth/profession_screen.dart';
import 'package:myassistant/screens/avatar_identity_screen.dart';
import 'package:myassistant/screens/calendar_screen.dart';
import 'package:myassistant/screens/calls_screen.dart';
import 'package:myassistant/screens/chat_group_screen.dart';
import 'package:myassistant/screens/chat_new_screen.dart';
import 'package:myassistant/screens/chat_screen.dart';
import 'package:myassistant/screens/clients_screen.dart';
import 'package:myassistant/screens/clinic/appointments_screen.dart';
import 'package:myassistant/screens/clinic/clinic_screen.dart';
import 'package:myassistant/screens/clinic/clinic_settings_screen.dart';
import 'package:myassistant/screens/connect/assistant_call_screen.dart';
import 'package:myassistant/screens/connect/assistants_screen.dart';
import 'package:myassistant/screens/connected_apps_screen.dart';
import 'package:myassistant/screens/diagnostics_screen.dart';
import 'package:myassistant/screens/documents_screen.dart';
import 'package:myassistant/screens/email_setup_screen.dart';
import 'package:myassistant/screens/features_screen.dart';
import 'package:myassistant/screens/focus_screen.dart';
import 'package:myassistant/screens/hub_screen.dart';
import 'package:myassistant/screens/identity_record_screen.dart';
import 'package:myassistant/screens/listing/my_listing_screen.dart';
import 'package:myassistant/screens/listing/nearby_pros_screen.dart';
import 'package:myassistant/screens/lock_screen.dart';
import 'package:myassistant/screens/mcp_servers_screen.dart';
import 'package:myassistant/screens/meetings/meeting_detail_screen.dart';
import 'package:myassistant/screens/meetings/meeting_recorder_screen.dart';
import 'package:myassistant/screens/meetings/meetings_screen.dart';
import 'package:myassistant/screens/memory_screen.dart';
import 'package:myassistant/screens/news_screen.dart';
import 'package:myassistant/screens/notification_settings_screen.dart';
import 'package:myassistant/screens/phone/call_notes_screen.dart';
import 'package:myassistant/screens/pro/cases_screen.dart';
import 'package:myassistant/screens/pro/invoices_screen.dart';
import 'package:myassistant/screens/pro/leads_screen.dart';
import 'package:myassistant/screens/pro/legal_draft_screen.dart';
import 'package:myassistant/screens/quick_task_screen.dart';
import 'package:myassistant/screens/reminders_screen.dart';
import 'package:myassistant/screens/search_screen.dart';
import 'package:myassistant/screens/shortcuts_screen.dart';
import 'package:myassistant/screens/standing_rules_screen.dart';
import 'package:myassistant/screens/stocks_screen.dart';
import 'package:myassistant/screens/studio/studio_screen.dart';
import 'package:myassistant/screens/theme_colour_screen.dart';
import 'package:myassistant/screens/workspace/workspace_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

final screens = <String, Widget Function()>{
  'AirlinesScreen': () => const AirlinesScreen(),
  'AppointmentsScreen': () => const AppointmentsScreen(),
  'AssistantCallScreen': () => const AssistantCallScreen(hostId: 1),
  'AssistantSettingsScreen': () => const AssistantSettingsScreen(),
  'AssistantSetupScreen': () => AssistantSetupScreen(onDone: () {}),
  'AssistantsScreen': () => const AssistantsScreen(),
  'AuthScreen': () => const AuthScreen(),
  'AvatarIdentityScreen': () => const AvatarIdentityScreen(),
  'BusesScreen': () => const BusesScreen(),
  'CalendarScreen': () => const CalendarScreen(),
  'CallNotesScreen': () => const CallNotesScreen(),
  'CallsScreen': () => const CallsScreen(),
  'CaseDetailScreen': () => const CaseDetailScreen(caseId: 1),
  'CasesScreen': () => const CasesScreen(),
  'CashbackScreen': () => const CashbackScreen(),
  'ChatGroupScreen': () => const ChatGroupScreen(groupId: 1, title: 'Family and friends group'),
  'ChatNewScreen': () => const ChatNewScreen(),
  'ChatThreadScreen': () => const ChatThreadScreen(phone: '+919845012345', name: 'Ravi Kumar Venkatesh'),
  'ClientDetailScreen': () => const ClientDetailScreen(clientId: 1),
  'ClientsScreen': () => const ClientsScreen(),
  'ClinicScreen': () => const ClinicScreen(),
  'ClinicSettingsScreen': () => const ClinicSettingsScreen(),
  'ConnectedAppsScreen': () => const ConnectedAppsScreen(),
  'DiagnosticsScreen': () => const DiagnosticsScreen(),
  'DocumentsScreen': () => const DocumentsScreen(),
  'DraftPadScreen': () => const DraftPadScreen(),
  'EmailSetupScreen': () => const EmailSetupScreen(),
  'FeaturesScreen': () => const FeaturesScreen(),
  'FlightsScreen': () => const FlightsScreen(),
  'FocusScreen': () => const FocusScreen(),
  'HotelSearchScreen': () => const HotelSearchScreen(),
  'HotelsScreen': () => const HotelsScreen(),
  'HubScreen': () => const HubScreen(),
  'IdentityRecordScreen': () => const IdentityRecordScreen(),
  'InvoiceEditorScreen': () => const InvoiceEditorScreen(),
  'InvoicesScreen': () => const InvoicesScreen(),
  'JyotishScreen': () => const JyotishScreen(),
  'LeadsScreen': () => const LeadsScreen(),
  'LegalDraftScreen': () => const LegalDraftScreen(),
  'LockScreen': () => const LockScreen(),
  'McpServersScreen': () => const McpServersScreen(),
  'MeetingDetailScreen': () => const MeetingDetailScreen(id: 1),
  'MeetingRecorderScreen': () => const MeetingRecorderScreen(),
  'MeetingsScreen': () => const MeetingsScreen(),
  'MemoryScreen': () => const MemoryScreen(),
  'MyListingScreen': () => const MyListingScreen(),
  'NearbyProsScreen': () => const NearbyProsScreen(),
  'NewsScreen': () => const NewsScreen(),
  'NotificationSettingsScreen': () => const NotificationSettingsScreen(),
  'PermissionsScreen': () => PermissionsScreen(onDone: () {}),
  'PhoneVerifyScreen': () => const PhoneVerifyScreen(),
  'PhotoStepScreen': () => PhotoStepScreen(onDone: () {}),
  'PremiumScreen': () => const PremiumScreen(),
  'PriceCompareScreen': () => const PriceCompareScreen(),
  'ProDetailScreen': () => const ProDetailScreen(slug: 'dr-ravi'),
  'ProductDetailScreen': () => const ProductDetailScreen(query: 'iPhone 16'),
  'ProductSearchScreen': () => const ProductSearchScreen(query: 'iPhone 16'),
  'ProfessionScreen': () => ProfessionScreen(onDone: () {}),
  'QuickTaskScreen': () => const QuickTaskScreen(),
  'RecordedMeetingsScreen': () => const RecordedMeetingsScreen(),
  'RemindersScreen': () => const RemindersScreen(),
  'SearchScreen': () => const SearchScreen(),
  'ServicesScreen': () => const ServicesScreen(),
  'ShoppingListScreen': () => const ShoppingListScreen(),
  'ShortcutsScreen': () => const ShortcutsScreen(),
  'StandingRulesScreen': () => const StandingRulesScreen(),
  'StocksScreen': () => const StocksScreen(),
  'StudioScreen': () => const StudioScreen(),
  'ThemeColourScreen': () => const ThemeColourScreen(),
  'WalletScreen': () => const WalletScreen(),
  'WorkspaceScreen': () => const WorkspaceScreen(),
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The app's own letters: a test's stand-in font is far wider than any text.
  setUpAll(() async {
    const dir = 'assets/google_fonts/InterTight-';
    Future<ByteData> face(String w) async => ByteData.sublistView(await File('$dir$w.ttf').readAsBytes());
    for (final family in ['Roboto', 'InterTight', 'FlutterTest']) {
      final loader = FontLoader(family);
      for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
        loader.addFont(face(w));
      }
      await loader.load();
    }
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    // Plugins are not there in a test; every call answers null.
    for (final c in ['plugins.flutter.io/path_provider', 'github.com/QuisApp/flutter_contacts']) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(c), (_) async => null);
    }
    // No permission has been given.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('flutter.baseflow.com/permissions/methods'),
        (c) async => c.method == 'requestPermissions' ? {for (final p in c.arguments as List) p: 0} : 0);
  });

  for (final e in screens.entries) {
    testWidgets(e.key, (t) async {
      t.view.physicalSize = const Size(640, 1280);
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.reset);
      final said = <String>[];
      final old = FlutterError.onError;
      FlutterError.onError = (d) => said.add(d.toString().split('\n').take(14).join('\n'));
      await t.pumpWidget(MaterialApp(
        builder: (c, child) => MediaQuery(
            data: MediaQuery.of(c).copyWith(textScaler: const TextScaler.linear(1.4)), child: child!),
        home: Material(child: e.value()), // as the shell hosts its tabs
      ));
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 400));
      }
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(minutes: 2));
      FlutterError.onError = old;
      expect(said, isEmpty, reason: said.join('\n---\n'));
    });
  }
}

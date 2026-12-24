// Every sheet and pop-up on a small phone with large text, and again with the
// keyboard up: see support_small_phone.dart.
import 'package:myassistant/features/assistant/state/assistant_state.dart';
import 'package:myassistant/features/home/appointment_strip.dart';
import 'package:myassistant/features/home/messages_card.dart';
import 'package:myassistant/features/home/ride_sheet.dart';
import 'package:myassistant/features/meeting_prep/meeting_prep.dart';
import 'package:myassistant/features/meeting_prep/meeting_prep_sheet.dart';
import 'package:myassistant/features/people/address_sheet.dart';
import 'package:myassistant/features/reminders/reminder_popup.dart';
import 'package:myassistant/features/shopping/shopping_edit_sheet.dart';
import 'package:myassistant/features/shopping/shopping_list_screen.dart';
import 'package:myassistant/features/shopping/shopping_models.dart';
import 'package:myassistant/features/wallet/reward_popup.dart';
import 'package:myassistant/models/brief.dart';
import 'package:myassistant/models/reminder.dart';
import 'package:myassistant/screens/business_card_flow.dart';
import 'package:myassistant/screens/help_feedback_sheet.dart';
import 'package:myassistant/widgets/contact_picker_sheet.dart';
import 'package:myassistant/widgets/task_list_card.dart';

import 'support_small_phone.dart';

const _name = 'Venkataraghavan Subramaniam Krishnamoorthy';
const _long = 'Send the revised quotation for the rooftop solar plant to Siddiqui Brothers '
    'before the auditor arrives, and copy the accounts department on it';
const _address = 'Flat 14B, Sri Lakshmi Narasimha Towers, 221 Dr Radhakrishnan Salai, Mylapore, Chennai 600004';
// Always 10:48 pm, a wide time: what fits must not depend on when this runs.
final _today = DateTime.now();
final _soon = DateTime(_today.year, _today.month, _today.day + 1, 22, 48);
final _ms = _soon.millisecondsSinceEpoch;

final _reminders = [
  for (var i = 0; i < 9; i++)
    Reminder(id: i + 1, text: _long, dueAt: _soon.add(Duration(hours: i * 7)), done: i == 2, ring: i.isEven ? 'alarm' : 'gentle', deliver: i == 0 ? 'call' : 'notify'),
];

final phoneSheets = {
  'AppointmentsSheet': () => AppointmentsSheet(appointments: [
        for (var i = 1; i < 6; i++)
          BriefAppointment(id: i, withName: _name, atMs: _ms, profession: 'Chartered Accountant', modeLabel: 'Video call', purpose: _long, details: _long, when: 'Tomorrow at 4:30 pm'),
      ]),
  'MessageDetailSheet': () => MessageDetailSheet(
      group: MessageGroup(_name, [
        for (var i = 0; i < 8; i++)
          BriefMessage.fromJson({'id': i, 'from': _name, 'fromPhone': '+919845012345', 'text': _long, 'message': _long, 'at': _ms - i * 9000000, 'urgent': i == 0}),
      ])),
  'RideSheet': () => RideSheet(provider: 'uber', label: 'Uber', openApp: () async {}),
  'MeetingPrepSheet': () => MeetingPrepSheet(
      prep: MeetingPrep.fromJson({
        'meeting': {'id': '1', 'title': 'Quarterly review with the hospital administration board', 'startMs': _ms, 'start': _ms, 'location': _address},
        'summary': _long,
        'people': [
          {'name': _name, 'role': 'Chief Administrative Officer, South Zone', 'lastContact': 'Spoke 12 days ago', 'notes': _long},
          {'name': 'Priya S', 'role': '', 'lastContact': '', 'notes': ''},
        ],
        'context': [_long, _long], 'talkingPoints': [_long, _long, _long], 'asks': [_long], 'risks': [_long], 'known': true,
      })),
  'AddressSheetView': () => const AddressSheetView(card: AddressCard(name: _name, label: 'Weekend home and office', address: _address, phone: '+919845012345', saved: true)),
  'ReminderPopupSheet': () => ReminderPopupSheet(focus: _reminders.first, all: _reminders),
  'ShoppingEditSheet': () => const ShoppingEditSheet(
      item: ShoppingItem(id: 1, name: 'Cold pressed groundnut oil, five litre can', quantity: 2.5, unit: 'litre', details: _long, note: _long, store: 'Nilgiris Supermarket, Alwarpet', category: 'other'),
      categories: [ShoppingCategory('fruit', 'Fruit and Vegetables'), ShoppingCategory('dairy', 'Dairy, Eggs and Refrigerated'), ShoppingCategory('other', 'Everything Else')]),
  'GroceryAppSheet': () => const GroceryAppSheet(what: 'cold pressed groundnut oil, basmati rice and 12 more', apps: ['blinkit', 'zepto', 'instamart', 'bigbasket', 'jiomart']),
  'RewardDialog': () => const RewardDialog(reward: Reward(title: '14 Days in a Row', credits: 12500, badge: 'Day 14', lines: ['Come back tomorrow for 1,250 more.', '12,500 bonus credits in 6 days.'])),
  'CardResultSheet': () => const CardResultSheet(person: {
        'name': _name, 'title': 'Regional Director, Business Development', 'company': 'Siddiqui Brothers Infrastructure Private Limited',
        'phones': ['+919845012345', '+914428112233'], 'emails': ['venkataraghavan.subramaniam@siddiquibrothers.example.com'],
        'website': 'www.siddiquibrothers-infrastructure.example.com', 'address': _address,
      }),
  'HelpFeedbackSheet': () => const HelpFeedbackSheet(),
  'HelpFeedbackSheet for something the assistant made': () => const HelpFeedbackSheet(about: _long),
  'ContactPickerSheet': () => ContactPickerSheet(spokenName: _name, matches: [for (var i = 0; i < 9; i++) ContactMatch(id: '$i', name: '$_name $i', phone: '+91984501234$i')]),
  'TaskListSheet': () => TaskListSheet(groupId: 1, list: TaskList(1, 'Things to arrange before the wedding reception', [for (var i = 0; i < 12; i++) TaskItem(i, _long, i.isEven ? 7 : null, i.isEven ? _name : '', _ms)])),
  'NewTaskListSheet': () => const NewTaskListSheet(groupId: 1),
};

void main() => sweepScreens('doctor', sheets: phoneSheets);

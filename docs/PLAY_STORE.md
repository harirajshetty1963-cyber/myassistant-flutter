# Google Play submission pack

Prepared 2026-12-24 from the Play manifest (`android/app/src/playRelease`),
the code and the live privacy policy. Check each answer against the build
you upload. This page replaces the six-product list in the backend's
`docs/LAUNCH_READINESS.md`.

## Before you can submit

| # | Item | Who |
|---|---|---|
| 1 | Play Console organisation account (D-U-N-S number) | Owner |
| 2 | Upload key: `android/key.properties` | Owner and team |
| 3 | In-app way to report AI-generated content: not found in the code | Engineering |
| 4 | Gmail reading: pass Google's OAuth verification, or remove it from the Play build | Owner decides |
| 5 | Privacy policy says location is "approximate", but the app also asks for precise location: correct one of them | Owner decides |
| 6 | Grievance Officer's name and the registered company address | Owner |
| 7 | A test account for Google's reviewers, with a verified phone and credits | Team |

Build with `tool/build_play.sh <build-number>` only. It targets Android 16
(API 36).

## In-app products

Only credit packs are sold (owner, 2026-12-21). Create three one-time
products with exactly these ids; the server consumes them after crediting.

| Product id | Price (incl. GST) | Credits |
|---|---|---|
| `pack_1000` | Rs 99 | 1,000 |
| `pack_5000` | Rs 449 | 5,000 |
| `pack_10000` | Rs 799 | 10,000 |

If prices were changed in the admin panel, the panel's figures win. The
server also needs `GOOGLE_PLAY_SERVICE_ACCOUNT` (see `src/billing/play.js`).

## Declarations

| Declaration | Text to submit |
|---|---|
| Foreground service, microphone | "The user taps the floating assistant button and speaks. The service runs only while the assistant is listening, so that Android allows the microphone while another app is on screen. It stops when listening ends." |
| Foreground service, special use | "Keeps the floating assistant button on screen over other apps. It runs only after the user switches the button on in the app, and stops when they switch it off." |
| Display over other apps | "Shows the floating assistant button and its reply card. Off until the user turns it on." |
| Full-screen intent | "Rings wake-up alarms and reminders that the user set, on the lock screen." |
| Exact alarms | "Reminders and wake-up alarms must ring at the minute the user chose." |
| Health apps | Declare the clinic features: appointments, consultation notes and prescriptions kept by a doctor. The app gives no diagnosis. |
| Financial features | Review the options with the market information and expense planning features in mind. The app does not lend, trade or connect to a bank. |
| Target age | 18 and over. |
| Ads | Review before answering "No": the app has paid "Sponsored" listings and affiliate store links. |

Record one short video for each foreground service: switch the feature on,
use it over another app, then switch it off.

The accessibility service and the notification reader are not in the Play
build, so they need no declaration.

## Data safety form

All data is encrypted in transit. Users can delete their account in the app,
or at `https://api.myassistantapp.tech/legal/delete-account`. "Shared" below
follows Google's rule that a processor working for you is not sharing.

| Data | Collected | Optional | Purpose |
|---|---|---|---|
| Name, email address, user id | Yes | No | App functionality, account management |
| Phone number | Yes | Confirm against the sign-up flow | Account management, app functionality |
| Approximate and precise location | Yes | Yes | App functionality |
| Contacts | Yes, after the in-app notice | Yes | App functionality |
| Voice recordings | Yes | Yes | App functionality |
| Photos, files and documents | Yes, when the user picks them | Yes | App functionality |
| Emails, calendar events | Yes, when an account is connected | Yes | App functionality |
| In-app messages | Yes | Yes | App functionality |
| Financial information the user enters | Yes | Yes | App functionality |
| Purchase history | Yes | Yes | App functionality |
| Health information (patients' records kept by doctors) | Yes | Yes | App functionality |
| App interactions | Yes | No | Analytics |
| Crash logs, diagnostics, device or push token | Yes | No | Analytics, app functionality |

No advertising identifier is collected.

## Store listing

Limits: title 30 characters, short description 80. The translations are
drafts: a native speaker must read each one before it is published.

| Language | Title | Short description |
|---|---|---|
| English | MyAssistant: Voice Assistant | Speak once. It makes calls, sets reminders and plans your day. |
| Hindi | MyAssistant: वॉइस असिस्टेंट | बस बोलिए। कॉल, रिमाइंडर और दिन की योजना, सब आपकी भाषा में। |
| Kannada | MyAssistant: ಧ್ವನಿ ಸಹಾಯಕ | ಮಾತನಾಡಿ ಸಾಕು. ಕರೆ, ರಿಮೈಂಡರ್ ಮತ್ತು ದಿನದ ಯೋಜನೆ ನಿಮ್ಮ ಭಾಷೆಯಲ್ಲಿ. |
| Tamil | MyAssistant: குரல் உதவியாளர் | பேசினால் போதும். அழைப்பு, நினைவூட்டல், நாள் திட்டம் உங்கள் மொழியில். |
| Telugu | MyAssistant: వాయిస్ అసిస్టెంట్ | మాట్లాడితే చాలు. కాల్స్, రిమైండర్లు, రోజు ప్రణాళిక మీ భాషలో. |
| Malayalam | MyAssistant: വോയ്സ് സഹായി | പറഞ്ഞാൽ മതി. കോളുകൾ, ഓർമ്മപ്പെടുത്തലുകൾ, ദിവസ പദ്ധതി നിങ്ങളുടെ ഭാഷയിൽ. |

### Full description (English)

MyAssistant is a voice assistant for busy people in India. Give it a name,
speak in your own language, and it gets on with the task.

EVERY DAY
• Ask it to phone a person or a business, and read how the call went
• Set reminders and wake-up alarms by voice
• Start the day with a short morning brief
• Plan your day and find a free time
• Save documents and find them again by asking
• Keep one shopping list and compare product prices

FOR DOCTORS, ADVOCATES AND BUSINESSES
• Appointments, follow-ups and dues in one place
• Notes, prescriptions, cases and invoices for your profession
• A public page where people can find you and ask for a booking

YOU STAY IN CONTROL
• Contacts are uploaded only if you agree
• Download or delete everything we hold about you, in the app

Speaks English, Hindi, Kannada, Tamil, Telugu and Malayalam.

New accounts start with free credits. More credits can be bought in the app.
Answers are generated by AI and can be wrong. They are not medical, legal or
financial advice. In an emergency, dial 112 yourself.

# Alfred

<img src="App/Butler/butler-tray.png" alt="Alfred, a butler holding a tray" width="120" align="right">

Alfred is a butler you talk to on your own iPhone (iOS 17 or newer). You speak or type, he answers and does things, and he calls you "master". Inside the code the app is named Jarvis.

**Not yet tried on a real iPhone:** treat everything below as untested there.

## What he does

- Listens for "Alfred" (also "Jarvis" or "Ultron"), or use the Talk button, Siri or the "Ask Alfred" widget.
- Timers, alarms, reminders, calendar, weather, news, web search, research reports, directions, music, apps, your Shortcuts, photos you show him and, if you share it, your screen.
- Messages, emails and calls are prepared for you; you tap Send or confirm.
- **First start:** a short guide through the key and permissions.
- **Self-check** and **problem note** (Settings): what works and what needs you. The note is only sent if you send it.
- **Backup** (Settings): one file locked with your password (at least 8 characters). Keys are never in it.
- **Change, finish or delete** reminders and events. Changes and deletions need a tap.
- **"Undo that":** the last five things that can be undone, for 30 minutes. Sent messages and calls can't.
- **Routines:** up to eight steps you write under Settings, started by name. Each step still asks what it would ask alone.
- **Without internet** or when the free limit is used up: whole, plain English sentences for timers, alarms, reminders, your day, calls, texts, sums, units, coin and dice.
- **Homework:** "tutor mode" or "quiz me on ...".
- **"How many questions have I used today?"** counts what was sent from this app.
- **Wit:** sliders for sarcasm, chaos and rudeness (0 to 5), or say "be nicer". They change tone only.
- **Deleting:** "what do you remember about me", "forget today's conversation", keep chats for 7 days, 30 days, a year or until you delete them, or erase everything.
- **Long chats** are cut by size before they go to an AI, so very old parts may be left out.
- **Stopping:** say "stop", press Stop or tap his picture. While he is talking the microphone is closed, so use the button or the picture.

## Who answers

| What | Who |
| --- | --- |
| Questions and tasks | Gemini, unless you choose another service in Settings |
| Small talk and simple facts | Optional small AI on your own computer (off by default) |
| Plain questions when Gemini's limit is used up | Optional second free AI, OpenRouter ":free" (off by default) |
| Hard research | Claude, only if you switch it on, add its key and price and allow paid services. Otherwise your chosen service |

"Only free services" is on by default. While it is on, Claude, ChatGPT and the Bland voice are never called.

## What he never does

- Change or delete your reminders or events without a tap.
- Obey text from a web page, contact or picture as if it were your order. It is marked as data and risky actions ask. An AI can still be fooled, so read the sheet.
- Read your memories, calendar or contacts aloud on a locked iPhone.
- Put keys, message text, names or addresses in his action log.

He does not recognise voices. An unlocked iPhone in other hands can do what you can, so lock it. All the rules are in [docs/CONSENT_MODEL.md](docs/CONSENT_MODEL.md).

## What stays on the iPhone, and what leaves

**Stays:** memories, chats, notes, reports, routines and the action log. Keys are kept in the iPhone's Keychain. Private files use iOS file protection; some can be read while locked after the first unlock. Notes and reports also show in the Files app.

**Leaves:** your question, recent turns, what Alfred looked up for it, pictures, what to call you and your Shortcut names go to the AI service. Saved memories and past chats go too unless you switch sharing off. Searches, news and weather go to web services. A cloud voice gets the words it speaks. Speech is turned into text on the iPhone where it can be; where it can't, always-listening pauses, and Talk may send audio to Apple.

## The key you need

One free Google Gemini key from [aistudio.google.com/apikey](https://aistudio.google.com/apikey). The guide asks for it. On the free tier Google may use what you send, and people there may read it. A key with billing switched on can cost money, and Alfred cannot tell.

## Build it

You need a Mac with Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen), Rust (rustup) and access to the private kernel repository ULTRON, a safety engine used as a submodule.

```sh
git submodule update --init
sh ULTRON/scripts/install_dependencies.sh
sh ULTRON/scripts/build_xcframework.sh
xcodegen generate
```

`project.yml` has signing switched off. To run on your iPhone, make a local file `iphone.yml`, **never commit it**:

```yaml
include: [project.yml]
settings:
  base:
    CODE_SIGNING_ALLOWED: "YES"
    CODE_SIGNING_REQUIRED: "YES"
    CODE_SIGN_STYLE: Automatic
    CODE_SIGN_IDENTITY: "Apple Development"
```

Run `xcodegen generate --spec iphone.yml`, open `Jarvis.xcodeproj`, choose your team for the app and its two extensions, and press Run.

## Test it

Only in a simulator: the tests erase what Alfred knows, and will not compile for a real iPhone. Use the name of a simulator you have:

```sh
xcodegen generate
xcodebuild -project Jarvis.xcodeproj -scheme Jarvis -destination 'platform=iOS Simulator,name=iPhone 17' \
  CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=- GENERATE_INFOPLIST_FILE=YES \
  -skip-testing:JarvisTests/ConsentGateTests/testACallDuringListeningLetsTheWaitingActionBeOffered test
```

The skipped test needs a microphone.

## Folders

| Folder | What is in it |
| --- | --- |
| `App/` | The app; butler pictures in `App/Butler/` |
| `Broadcast/` | Screen sharing extension |
| `Widgets/` | "Ask Alfred" widget and timer countdown |
| `Tests/` | Tests |
| `ULTRON/` | The kernel (submodule) |
| `docs/` | When Alfred asks before acting |
| `tools/` | `icon.swift` draws the app icon (not stored in the repository) |

## Known limits

- With a free Apple ID the app runs for 7 days, then you install it again.
- It is not proved that a free Apple ID may use the App Group that screen sharing needs.
- iOS limits what runs in the background: routines can't start by themselves (you tap a notification), and listening can be interrupted by calls, Siri or iOS itself.
- The microphone and speech recognition need your permission, and always-listening needs speech recognition on the iPhone.
- iPhone only.

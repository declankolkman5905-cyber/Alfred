# Alfred

<img src="App/Butler/butler-tray.png" alt="Alfred, a butler holding a tray" width="120" align="right">

Alfred is a butler you talk to on your own iPhone. You speak or type, he answers and does things, and he calls you "master". Inside the code the app is named Jarvis.

**Not yet tried on a real iPhone:** treat everything below as untested there.

## Download on your iPhone (no Xcode)

[Open the latest release on your iPhone](https://github.com/declankolkman5905-cyber/Alfred/releases/latest) and download **Jarvis.ipa**. Sign in with your GitHub account if GitHub asks. Every push to `main` or `freecode/pilot-deck` is set to build a new `Jarvis.ipa` on GitHub Actions and replace that download. **Check the release date and the newest Build Alfred run first:** if the run failed, the release is an older build. You do not need a Mac or Xcode for the download.

**One-time setup (free):** Apple will not install an unsigned app by itself. Install [SideStore](https://sidestore.io) once using a computer and cable ([SideStore guide](https://docs.sidestore.io/docs/installation/prerequisites)). After that, you do not need a computer.

**Install or update from the iPhone:**

1. Open SideStore and connect LocalDevVPN.
2. On the iPhone, copy this link into Safari to install in one tap: `sidestore://install?url=https%3A%2F%2Fgithub.com%2Fdeclankolkman5905-cyber%2FAlfred%2Freleases%2Flatest%2Fdownload%2FJarvis.ipa`
3. If the link does not open SideStore: download `Jarvis.ipa` from the release page, tap the file, choose **Share**, then **SideStore**, and tap **Install**.
4. SideStore signs Alfred with your free Apple ID. Open SideStore before 7 days pass and refresh. A new build installs over the old app and keeps your data.

**If the download does not build:** open GitHub Actions and check **Build Alfred**. A private repository can stop when its Actions billing limit is reached. Use the free Codemagic build below, or make the repository public for free macOS build minutes and no GitHub sign-in on the phone.

### Free build with Codemagic

Codemagic's free plan builds a private repository on a macOS M2 machine. It needs no card and gives 250 minutes a month. Each build must stay under 60 minutes.

1. On your phone or computer, open [codemagic.io](https://codemagic.io) and sign in with GitHub.
2. Add the `Alfred` repository. Allow Codemagic to read it when GitHub asks.
3. Let Codemagic use the file `codemagic.yaml` in the repository, then tap **Start new build** and choose **Alfred unsigned IPA**.
4. When the build is green, download the artifact **Jarvis.ipa** and its `Jarvis.ipa.sha256` file.
5. Tap `Jarvis.ipa` on the iPhone, choose **Share**, then **SideStore**, and tap **Install**. Or open SideStore and choose the downloaded file.

Codemagic keeps build artifacts for 30 days. Start a new build before the old one expires.

## What you can say

| You say | He does |
| --- | --- |
| "Alfred" | Pours the tea and opens the iPhone's sharing sheet. You tap Start yourself |
| "Alfred" and a question | Answers at once, no tea |
| "Alfred, set a timer for 5 minutes" | Sets it himself, without an AI |
| "Alfred, pilot" | Asks what to do, then guides you on your shared screen, and taps if you set that up |
| "Alfred, pilot and play the next song" | Begins right away |
| "Play Sly and the Family Stone" | Opens Spotify or Apple Music at the results; you tap play. On a locked iPhone he tells you the sentence for Siri instead: "Hey Siri, play Sly and the Family Stone on Spotify" |
| Just keep talking | After an answer from the AI he listens for four more seconds, so your next question needs no "Alfred". Not while music plays, and you can switch it off |
| "When do I have to leave?", "Remind me when I have to leave for the dentist on foot" | Finds your next appointment with a place, asks Apple Maps for the travel time and adds ten minutes. No AI is asked; Apple Maps gets the place and where you are |
| "Give me my evening report", "What did you do today?" | Counts what he did for you today from his own log, then reads what starts tomorrow from your calendar. No AI is asked. On a locked iPhone he reads neither. |
| "Undo that" | Takes back one of the last five things that can be undone |
| "Stop" | Stops. While he is talking, use the Stop button or tap his picture |

"Jarvis" and "Ultron" work as names too.

## Who answers

| Question | Who answers | Cost |
| --- | --- | --- |
| **Everyday:** sums, units, time and dates, timers, alarms, reminders, your day, battery, flashlight, opening an app, coin, dice | His own brain on the iPhone, at once, with or without internet. It needs a whole, plain English sentence; anything less clear goes to Gemini | Free |
| **Moderate:** other questions and tasks | Gemini, unless you choose another service in Settings. If it fails, another service you set up may answer, and Alfred says so | Free with a free key |
| **Hard:** "think hard" and the like | Claude, only if you switch it on, add its key and price, allow paid services and leave room under your spending limit. Until then your chosen service, with more time to think | Claude charges for every question |

"Only free services" is on by default. While it is on, Claude, ChatGPT and the Bland voice are never called.

In tutor mode, in a quiz or with a picture, these questions go to the AI too, so his own brain doesn't give the answer away.

Two more can help, both off by default: a small AI on your own computer for small talk and simple facts, and a second free AI (Groq, or an OpenRouter ":free" model) for plain questions when Gemini's limit is used up. With a free Groq key, "Get a second opinion" works without paying too. Saving that key switches Groq on.

## Which iPhones and iOS versions

| iOS | Does he work? | Tested? |
| --- | --- | --- |
| 27 | Yes | iOS 27.3, on a simulated iPhone 14 Plus and iPhone 18 Pro |
| 26 | Yes | iOS 26.5, on a simulated iPhone 14 Plus and iPhone 17 Pro |
| 18 | Built for it | Not tested: Apple no longer offers it for testing in this Xcode |
| 17 | Built for it, without the "Talk to Alfred" button, which needs iOS 18 | Not tested, for the same reason |
| 16 and older | **Not compatible.** The app uses parts that Apple added in iOS 17 | No |

iOS 17 runs on the iPhone XS, XR and newer. Not for iPad, Mac or Apple Watch.

## What he does

- Listens for "Alfred" (also "Jarvis" or "Ultron") unless you switch always-listening off, or use the Talk button, Siri or the "Ask Alfred" widget. On iOS 18 and later there is also a "Talk to Alfred" button for the Lock Screen, Control Center and the Action button.
- Timers and alarms (say which are set, or cancel them; he asks first), reminders, calendar, weather, news, web search, research reports, directions, music, apps, your Shortcuts, photos you show him and, if you share it, your screen.
- Messages, emails and calls are prepared for you; you tap Send or confirm.
- **First start:** a short guide through the key, permissions and Lock Screen controls.
- **Self-check** and **problem note** (Settings): what works and what needs you. The note is only sent if you send it.
- **Outside the app** (Settings, off at first): he stands in a small window over other apps and on the Lock Screen with a Stop button. While he guides you on your shared screen, the window shows his hand on the spot. Say "Alfred, pilot" in the other app and he asks what to do, or "Alfred, pilot and play the next song" and he begins. "Alfred" alone, said while you look at him, opens the iPhone's sharing sheet and pours the tea; you tap Start yourself, and a switch in the voice settings turns this off.
- **Tapping for you** (optional, off at first): with a helper started from your Mac he taps in the apps you choose. See [Let him tap](#let-him-tap-optional).
- **Backup** (Settings): one file locked with your password (at least 8 characters). Keys are never in it.
- **Change or delete** reminders and events, and finish reminders. Changes and deletions need a tap.
- **"Undo that":** the last five things that can be undone, for 30 minutes. Sent messages and calls can't.
- **Routines:** up to eight steps you write under Settings, started by name. Each step still asks what it would ask alone.
- **Without internet**, or when no AI service can answer, his own brain carries on with the everyday things, calls and texts.
- **Homework:** "tutor mode" or "quiz me on ...".
- **"How many questions have I used today?"** counts what was sent from this app.
- **Wit:** sliders for sarcasm, chaos and rudeness (0 to 5), or say "be nicer". They change tone only.
- **Deleting:** "what do you remember about me", "forget today's conversation", keep chats for 7 days, 30 days, a year or until you delete them, or erase everything.
- **Long chats** are cut by size before they go to an AI, so very old parts may be left out.
- **Stopping:** say "stop", press Stop or tap his picture. While he is talking the microphone is closed, so use the button or the picture.

## What he never does

- Change or delete your reminders or events without a tap.
- Treat text from a web page, calendar entry or picture as your order. It is marked as data, and after it risky actions ask. An AI can still be fooled, so read the sheet.
- Read your memories, calendar or contacts aloud on a locked iPhone.
- Run a Lock Screen or Control Center button on a locked iPhone: iOS asks for Face ID or your passcode before Alfred opens. A Lock Screen widget shows only short updates.
- Put keys, message text, names or addresses in his action log.

While he waits for his name, speech recognition is off until there is sound, and off again after three quiet seconds. He does not recognise voices. In other hands, an unlocked iPhone can hear your agenda, read your chats and tap yes, so lock it. Some things, like backup and the action log, still need Face ID or your passcode. All the rules are in [docs/CONSENT_MODEL.md](docs/CONSENT_MODEL.md).

## What stays on the iPhone, and what leaves

**Kept on the iPhone:** memories, chats, notes, reports, routines and the action log. Keys are kept in the iPhone's Keychain. Private files use iOS file protection; some can be read while locked after the first unlock. Notes, reports, chats and memories also show in the Files app.

**Leaves:** your question, recent turns, what Alfred looked up for it, pictures, what to call you and your Shortcut names go to the AI service. Saved memories and older chats go too unless you switch sharing off. Searches, web pages, news and weather (with your location, if you allow it) go to web services. A cloud voice gets the words it speaks. Speech is turned into text on the iPhone where it can be; where it can't, always-listening pauses, and Talk may send audio to Apple.

## What does not work

- iOS 16 and older: not compatible.
- Apple will not install an unsigned app by itself. The free route needs SideStore: one computer setup with a cable, then installs and refreshes work on the iPhone alone. With a free Apple ID the app stops after 7 days until SideStore refreshes it. A paid Apple Developer account avoids the 7-day limit.
- It is not proved that a free Apple ID may use the App Group that screen sharing needs.
- iOS limits what runs in the background: routines can't start by themselves (you tap a notification), and listening can be interrupted by calls, Siri or iOS itself.
- The microphone and speech recognition need your permission, and always-listening needs speech recognition on the iPhone.
- The floating window, the Lock Screen butler and the tapping helper were tried in simulators only, not yet on an iPhone.
- He appears outside the app only after you have opened him once; iOS ends the Lock Screen butler after 8 hours.
- He can't start music on a locked iPhone. iOS lets no app open another one there, and [Spotify's rules](https://developer.spotify.com/policy) forbid other assistants to control it by voice. Siri may.
- No app may start screen sharing by itself: you tap Start each time.
- The tapping helper has to be started from a Mac, and again after each restart of the iPhone.
- His own brain and the tapping helper understand English only.
- How well he hears his name from across a room is not known yet.

## Optional Brain server on a computer

The iPhone app works without it. `ALFRED-Brain/` can run on a computer with a local model or server-side keys. Bind every client key to one owner ID in `.env`:

```sh
ALFRED_API_KEYS_JSON='{"alfred":"<a random key of at least 32 characters>"}'
ALFRED_CLIENT_USER_IDS_JSON='{"alfred":"owner-1"}'
```

Client names are `alfred`, `jarvis` or `ultron`. Use a pseudonymous user ID, never an email address. A request for any other `user_id` gets `403`. Startup fails if a client key has no binding. Details are in [ALFRED-Brain/docs/API_CONTRACT.md](ALFRED-Brain/docs/API_CONTRACT.md) and [ALFRED-Brain/docs/SECURITY.md](ALFRED-Brain/docs/SECURITY.md).

## The key you need

One free Google Gemini key from [aistudio.google.com/apikey](https://aistudio.google.com/apikey). The guide asks for it. On the free tier Google may use what you send, and people there may read it. A key with billing switched on can cost money, and Alfred cannot tell.

Optional: a free Groq key from [console.groq.com/keys](https://console.groq.com/keys), under Settings, AI brain. Groq gets a plain question only when Gemini is used up. For a second opinion it also gets your last question and answer, unless they were private. As with Gemini, a Groq account with billing switched on can cost money, and Alfred cannot tell.

## Build it on a Mac (optional)

You do not need this to put Alfred on your iPhone. Use it only to build the code yourself. You need a Mac with Xcode, [XcodeGen](https://github.com/yonaskolb/XcodeGen), Rust (rustup) and Python 3. ULTRON, the safety engine, is in this repository.

```sh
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

Run `xcodegen generate --spec iphone.yml`, open `Jarvis.xcodeproj`, choose your team for the app and its two extensions, and press Run. If Xcode says the app ID `com.myjarvis.app` is taken, use your own ID in your local copy.

## Let him tap (optional)

An iPhone app can't tap in other apps. A UI test started from a Mac can, so the project has a small one, `Hand/`. The idea comes from [Stardive](https://github.com/DanielOu1208/stardive); no code of it is used.

1. Install Alfred as above, with Developer Mode on. Keep the iPhone connected and unlocked.
2. On the Mac, in the folder with `Jarvis.xcodeproj`: `sh tools/hand.sh`. Leave that window open.
3. In Alfred: Settings, "Let Alfred tap for me", then choose the apps.

- It taps one spot at a time, only for Alfred, only on this iPhone. It cannot type or swipe.
- It leaves the tap to you when something says send, pay, delete, sign in or the like, when it can't tell what is there, or when the screen has changed. "Alfred, stop" still counts while he is looking.
- Only a few apps are offered: chess, music, video, maps and the calculator. No browser, because a web page can be a shop or a bank.
- While it runs, iOS shows that automation is running. Control-C on the Mac ends it. After restarting the iPhone, start it again.
- It reads English words, so the iPhone and the apps must be in English.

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
| `Widgets/` | "Ask Alfred" widget, timer countdown and the butler on the Lock Screen |
| `Hand/` | The tapping helper, a UI test |
| `Tests/` | Tests |
| `ULTRON/` | The safety kernel, before in the repository jarvis-ultron |
| `ALFRED-Brain/` | ChatGPT's Python brain server, before in the repository ALFRED-. It can answer with a local model, Gemini, ChatGPT or Claude (cloud use is off by default and capped), and keeps saved memory and chat history. For now it runs on a computer and is not built into the iPhone app |
| `docs/` | When Alfred asks before acting, troubleshooting, and the device test checklist |
| `tools/` | `hand.sh` starts the tapping helper. `icon.swift` draws the app icon. The GitHub build runs it (step "Make icon" in `.github/workflows/build.yml`); a build made as above has no icon until you do the same |

## More help

- [Troubleshooting](docs/TROUBLESHOOTING.md)
- [Device test checklist](docs/DEVICE_TEST_CHECKLIST.md)
- [Contributing](CONTRIBUTING.md)

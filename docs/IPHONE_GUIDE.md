# iPhone setup and first-run guide

This guide takes you from the source code to a working Jarvis on your iPhone.
Jarvis is shown on the phone as **Alfred**. ULTRON is the safety layer inside it.

Nothing in this guide has been tested on a real iPhone. Steps were checked
against the app's code and settings files only.

Some features were still being built when this was written. Every claim about
them is marked **[unverified]**. Check those claims against the app you actually
build before you rely on them.

## 1. What you get

- A unicorn-llama creature on screen, in a pastel night palette: a deep indigo
  sky, a soft violet glow and a rainbow mane.
- More voices:
  - iPhone voices, grouped by language and sorted by quality (enhanced and
    premium voices are marked).
  - Personal Voice, a copy of your own voice made by iPhone.
  - Cloud voices from OpenAI, Gemini, ElevenLabs and Bland AI.
- Find checkmate from the screen. Put a chess board on screen and ask.
- The screen pilot: Jarvis guides you through another app, one step at a time
  **[unverified]**.
- A spending limit, with prices you enter yourself **[unverified]**.
- An owner key and Face ID approval for risky steps **[unverified]**.

## 2. What an iPhone can't do

Read this first. It explains why the pilot works the way it does.

- No app can tap, type or scroll in another app. iOS does not allow it.
- There are no global hotkeys.
- Jarvis can only see your screen while the **Alfred Screen** broadcast is
  running. Without it, Jarvis can only use your latest screenshot.

So the pilot cannot press buttons for you **[unverified]**. It does four things:

1. It tells you where to tap.
2. It speaks.
3. It opens links.
4. It runs Shortcuts.

## 3. Build

You need an Apple ID and a way to install an app file on your iPhone. Use the
same method you used to install Jarvis before.

### Route A: GitHub

Use this if Jarvis already builds on GitHub for you.

1. Open a terminal in your Jarvis repository.
2. Apply the patch: `git apply jarvis-ultron.patch`
3. Add the ULTRON repository as a submodule at `ULTRON/`:
   `git submodule add <your jarvis-ultron repository URL> ULTRON`
   If that repository is private, the GitHub checkout needs access to it.
4. Commit the changes and push them.
5. Open the **Actions** tab on GitHub and wait for **Build Alfred** to finish.
   It first builds `UltronFFI.xcframework` with Rust, then builds the app and
   packages `Jarvis.ipa`. This can take up to 45 minutes.
6. Download `Jarvis.ipa` from the release tagged `latest` (titled **Alfred (latest build)**).
7. Install the IPA with iloader.

If the workflow stops with "Add the jarvis-ultron repository at ULTRON/", step 3
did not work. Check that the `ULTRON` folder holds `ios/UltronKit/Package.swift`. For a private ULTRON
repository and other problems, see [GITHUB_TRANSFER.md](GITHUB_TRANSFER.md).

### Route B: your Mac

Follow "Install on iPhone" in the [README](../README.md). In short:

1. Run `./scripts/install_ultron.sh` to build `UltronFFI.xcframework`.
2. Open the Jarvis project in Xcode and add `ios/UltronKit` as a local package.
3. Add **UltronKit** to the app target.
4. Under **Signing & Capabilities**, choose your Team. Keep **App Groups** on
   both the app and the broadcast extension, with the same group name.
5. On the iPhone, turn on **Settings > Privacy & Security > Developer Mode**.
   The phone restarts.
6. With a free Apple ID, trust your certificate under
   **Settings > General > VPN & Device Management**.
7. Connect the iPhone and press **Run**.

## 4. First launch

Open **Alfred**. iPhone asks for permission when a feature first needs it.
Each question comes with a short reason written by the app:

| Permission | Why the app says it needs it |
|---|---|
| Microphone | "Alfred listens for its name and your requests." |
| Speech recognition | "Alfred turns your voice into text on this iPhone." |
| Notifications | Reminders and the morning briefing. |
| Location (while using) | "Alfred uses your location for weather and directions." |
| Photos | "Alfred can look at your latest screenshot when you ask." |
| Camera | "Alfred can look through the camera when you ask." |
| Face ID | "Alfred uses Face ID so only you can approve risky actions and reset spending." |

The app also asks for calendars, reminders and contacts when you use them.

Tips:

- Say yes to the microphone and speech recognition. Nothing works by voice
  without them.
- Say no to anything you do not want. You can change it later in iPhone
  **Settings > Alfred**.
- To answer all the questions at once, open the **Settings** tab and tap
  **Grant all permissions**.
- Face ID is first asked when you approve something risky, not at launch.
- On first launch the app creates your owner key in the iPhone Keychain
  **[unverified]**. The key stays on this iPhone. Only Face ID can use it.

## 5. Settings, in order

Open the **Settings** tab. Work from the top down.

### AI brain

1. Under **Provider**, choose one: Google Gemini, OpenAI, Anthropic Claude,
   OpenRouter, or Other (OpenAI-compatible).
2. Paste your key into **Paste API key** and tap **Save key**. The field then
   says "Key saved. Paste to replace".
3. Leave **Model** blank to use the default, or type a model name.
4. If you chose Other, type the **Server address**.

### Spending **[unverified]**

Jarvis cannot guess what your provider charges. You tell it.

1. Open your provider's pricing page in a browser.
2. For each model you use, enter the **input** price and the **output** price
   per million tokens.
3. For each cloud voice you use, enter the price per million characters.
4. Set a **cap** (the most you want to spend) and a **window** (the time period
   the cap covers).

Until you do this, Jarvis says it needs the model's prices first and does not
run paid requests.

### Voice

1. Choose a **Voice engine**: iPhone voice, Personal Voice, OpenAI, Google
   Gemini, ElevenLabs or Bland AI.
2. Choose a **Voice**.
3. Tap **Preview voice** to hear it.
4. Use **Speed** to make it slower or faster.

**iPhone voice.** The list is grouped by language, best quality first. For
better voices, go to iPhone **Settings > Accessibility > Spoken Content >
Voices** and download an Enhanced or Premium voice. Then pick it here.
**Show novelty voices** adds the joke voices.

**Personal Voice.**

1. In iPhone **Settings > Accessibility > Personal Voice**, create your voice.
2. In Alfred, choose **Personal Voice** as the engine.
3. Tap **Allow Jarvis to use my Personal Voice**, then allow it.
4. Pick it under **Personal Voice**.

Your Personal Voice stays on the iPhone. If your iPhone does not support it,
the app says so.

**Cloud voices.**

- OpenAI and Gemini use the keys you saved under **AI brain**.
- ElevenLabs and Bland AI each need their own key. Paste it in the Voice
  section and tap **Save key**.
- For ElevenLabs, tap **Load my ElevenLabs voices**, then choose one. You can
  also paste a voice ID.
- Cloud voices cost money on your account with that company.

Two dates to know:

- OpenAI is retiring its speech voices on **6 January 2027**. After that date,
  the OpenAI voice stops working. Pick another engine before then.
- ElevenLabs' default voices expire on **31 December 2026**. Choose voices from
  your own ElevenLabs library, not the defaults.

## 6. Screen sharing

Jarvis sees other apps only while you share your screen.

1. On the Alfred tab, tap **Screen** (it reads **Sharing** while live). Or open
   **Control Center**, long-press **Screen Recording** and choose **Alfred
   Screen**.
2. Tap **Start Broadcast**.
3. Switch to the app you want help with.
4. To stop, open Control Center and tap the red recording button.

Note: one line in the app's Settings text still says "Jarvis Screen". The
broadcast itself is named **Alfred Screen**.

You can control when Jarvis looks. In **Settings > Screen**, set **Looking at
the screen** to **When you mention it**, **Every request** or **Never**.

## 7. Pilot **[unverified]**

The pilot walks you through a task in another app.

1. Start the broadcast first (section 6).
2. Say "Pilot: ..." followed by the task, or tap the **Pilot** button.
3. Jarvis speaks **one step at a time**. Do the step, for example tap a button.
4. Jarvis looks at the screen again and gives the next step.

Rules the pilot follows:

- Payments, deletions, account changes, messages and Shortcuts ask you first.
  Tap **Allow**, then confirm with Face ID.
- You can **Stop** at any time.
- It takes at most 20 steps.
- Every step sends a screenshot to your AI provider.
- The log keeps only lengths and decisions. It never keeps the text.

## 8. Chess

1. Put the chess board on screen, as large as you can.
2. Make sure screen sharing is on, or take a screenshot first.
3. Say or type: "find checkmate in 5". You can ask for 1 to 6 moves. The
   default is 5.

Jarvis reads the position, says it back to you, then searches for a forced
mate. The answer is a proof for the position **as Jarvis read it**.

A screenshot cannot show castling rights or en passant rights. If they are
different from what Jarvis assumed, the answer can be wrong. If Jarvis cannot
read the board, make it fill the screen and try again.

## 9. Reset spending **[unverified]**

When Jarvis reaches your spending limit, it stops and asks for you.

1. Open **Settings > Spending**.
2. Type `reset spend`.
3. Confirm with Face ID.

Only you can do this. Jarvis cannot reset it by itself.

## 10. Troubleshooting

| What you see | What to do |
|---|---|
| "No screen image is available" or "I can't see your screen" | Start the broadcast (section 6), or take a screenshot and ask again. If you use the screenshot, allow Photos. |
| Jarvis says it needs the prices first | Open **Settings > Spending** and enter them **[unverified]**. |
| "Open Alfred to approve this" | A risky step is waiting for Face ID. Open Alfred and approve it **[unverified]**. |
| A cloud voice sounds like the iPhone voice | Cloud voices fall back to the iPhone voice when you are offline or the key is missing or wrong. Save the key again. |
| "I couldn't read the board clearly" | Make the board fill the screen and try again. |
| Always-listening is paused | The iPhone cannot recognize speech offline. Use **Talk** or Siri. |
| The build fails on GitHub | Open the **build-log** file saved with the run. It lists each error. |

## 11. Privacy

What leaves your phone, and when:

- **Your requests** go to the AI provider you chose, every time you ask.
- **Screenshots and camera pictures** go to that provider when Jarvis looks at
  your screen or camera. In the pilot, that is every step **[unverified]**.
- **Voice text** goes to a cloud voice company only if you chose a cloud voice.
  The text Jarvis speaks is what is sent.
- The iPhone voice and Personal Voice stay on the phone.

What stays on the phone:

- Your API keys live in the iPhone Keychain.
- Your owner key lives in the Keychain and never leaves the iPhone
  **[unverified]**.
- The spending files hold only numbers: prices, totals and limits
  **[unverified]**.
- The pilot log holds lengths and decisions, never text **[unverified]**.

For how ULTRON decides what is allowed, see [SECURITY.md](../SECURITY.md). For
the developer side, see [JARVIS_INTEGRATION.md](JARVIS_INTEGRATION.md).

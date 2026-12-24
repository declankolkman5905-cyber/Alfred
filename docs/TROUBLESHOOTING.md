# Troubleshooting

## Install and updates on the iPhone

- **The download will not install by itself.** Apple does not install an unsigned app. Set up SideStore once with a computer and cable ([SideStore guide](https://docs.sidestore.io/docs/installation/prerequisites)). After that, install and refresh from the iPhone.
- **SideStore says the app expired.** Connect LocalDevVPN in SideStore and tap Refresh. A free Apple ID signature lasts 7 days.
- **GitHub asks you to sign in.** This repository is private. Sign in with your GitHub account on the iPhone.
- **No new build is on the Releases page.** Open GitHub Actions and select **Build Alfred**. Check the latest run. A private repository can stop when its free Actions minutes or billing limit is reached. Make the repository public (free macOS minutes) or add a GitHub spending limit. No Mac or Xcode is needed for the build.
- **The SideStore link does not open SideStore.** Download `Jarvis.ipa` from the release, tap the file, choose **Share**, then **SideStore**. Or open SideStore, tap **+**, choose **Install from URL**, and paste the Jarvis.ipa link.

## Pilot and screen sharing

- **Sharing help stays on screen.** Open Control Center, touch and hold Screen Recording, pick **Alfred Screen**, then tap Start Broadcast. On iOS 27 the words may say Start Sharing.
- **The pilot deck says ERROR.** Read the banner directly under the deck. It gives the reason in plain words. Fix that cause, then start again.
- **The pilot deck stays READY after Stop.** Close and open Pilot again. A stopped run keeps its steps until you start a new one.
- **The pilot stops after 20 steps.** That is the safety cap for one run. Start again with the next part of the job.
- **The pilot does not tap.** Tapping is a separate switch in Settings that is off at first. The optional tapping helper needs a Mac and must be started again after the iPhone restarts. Without it, Alfred points and you tap.
- **A step needs you, but you are in another app.** Open Alfred within 2 minutes, or the step is declined.

## Voice and AI answers

- **Alfred does not hear his name.** Open Settings, then Self-check. Allow microphone and speech recognition. Always-listening needs speech recognition on the iPhone.
- **No answer from Gemini.** Check your key in Settings under AI brain. Check that **Only free services** allows the service you chose, and check the Spending limit.
- **A cloud voice does not speak.** Check its key and check Spending. Offline voices work without internet.
- **The Brain server returns 403.** Each client key must match its owner in `ALFRED_CLIENT_USER_IDS_JSON` on the server. Do not put `user_id` for another owner in the request.

## Lock Screen and widgets

- **Talk to Alfred is missing.** Use iOS 18 or later. Touch and hold the Lock Screen, tap Customize, then Lock Screen, then Add Widgets. For Control Center, open it, tap +, then Add a Control.
- **A Lock Screen button asks for Face ID or the passcode.** iOS does this by design. It keeps private things safe while the iPhone is locked.
- **The floating window or Lock Screen butler is missing.** Open Alfred once after install. Settings must allow the small window. iOS ends the Lock Screen butler after 8 hours.

## What to send for help

Open Settings, run **Self-check**, then open **Problem note**. The note hides keys, names, places and what you said. Send it only if you choose.

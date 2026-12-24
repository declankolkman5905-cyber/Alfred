# Device test checklist

Use this list on a real iPhone before you call a build ready. The simulator does not prove Lock Screen, signing or screen sharing.

## Install from the phone

- [ ] Open the latest release page on the iPhone and download `Jarvis.ipa`.
- [ ] Install it through SideStore with no computer connected.
- [ ] Open Alfred. The first-start guide shows 7 pages.
- [ ] The guide explains the Lock Screen widget and the Talk to Alfred control.
- [ ] The new build opens over the old one and keeps memories and settings.

## Lock Screen and widgets

- [ ] Add the Ask Alfred widget to the Lock Screen.
- [ ] Add the Talk to Alfred control to Control Center.
- [ ] Tap the control while unlocked. Alfred opens and listens.
- [ ] Tap the control while locked. iOS asks for Face ID or the passcode before Alfred opens.
- [ ] The Lock Screen widget shows no memories, calendar events, names or messages.

## Pilot

- [ ] Open Pilot. The deck shows READY with STEPS 00/20.
- [ ] Start is off until screen sharing is live.
- [ ] Share the screen, start a simple goal, and check the status changes from ACQUIRING to GUIDING.
- [ ] The step readout counts up, such as 03/20.
- [ ] The spoken line shows once, under ALFRED SAID.
- [ ] A high-risk step shows NEEDS YOU, Allow and Stop. Both buttons work.
- [ ] Finish a run. The badge says DONE and the banner says Done.
- [ ] Press Stop. The badge says STOPPED and the banner says Stopped.
- [ ] Cause an error, such as turning off screen sharing before the run sees a picture. The badge says ERROR and a red banner gives the reason.
- [ ] The empty step box shows the next thing to do.
- [ ] Set a large text size. The deck text grows and does not cover the Stop button.
- [ ] Turn on VoiceOver. It reads the deck status, step count out of 20, risk, and the outcome banner.

## Locked iPhone

- [ ] Lock the iPhone. Ask for a memory or the calendar by Siri. Alfred refuses or asks you to unlock.
- [ ] End the Lock Screen butler with Stop. Nothing more happens.

## Refresh

- [ ] Push a small change. Wait for the Build Alfred workflow to finish.
- [ ] On the iPhone, tap the SideStore install link or open the new `Jarvis.ipa` in SideStore.
- [ ] Install the new build and check the changed screen.

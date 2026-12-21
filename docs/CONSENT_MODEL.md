# Alfred privacy and action-consent model

This document describes the intended enforcement points for private reads and phone actions. It is a security contract for the iPhone app, not a claim that every platform permission has been exercised on a device.

## Three distinct stages

### 1. Read

Reading private information is a separate operation from answering a general question. The app presents a native Alfred consent prompt before these tool paths access information:

- Screen or screenshot content, including the chessboard-reading path.
- Contacts.
- Current location when requested by a tool.
- Calendar events and Reminders.
- Saved memories and custom-agent instructions. Running a custom agent first asks to read its local instructions, then asks separately before execution; its instructions are treated as untrusted context.
- Clipboard text.
- Device telemetry.
- The wake-word agenda read (Calendar events and Reminders), which is composed locally and not sent to the AI provider.

The prompt should explain what Alfred wants to read and whether the result will be sent to the configured AI provider. A denial or unavailable consent UI fails closed. Screen access denied during a turn is not requested again through the fallback screen tool.

The app's OS-level permissions (Contacts, Calendar, Reminders, Location, Photos, Camera, Microphone, Speech Recognition) remain separate. A user granting an iOS permission does not itself authorize Alfred to read that data for a particular request. Parent assistant turns and nested custom agents share a single consent session, so a granted/denied read scope and the one-action budget cannot be reset by handing work to an agent.

### 2. Prepare

A phone action is only prepared when Alfred creates a `PendingAction`. Preparing an action must not open an app, send a message, start a call, run a shortcut, or change device state.

Only one side effect or queued phone action is allowed per assistant request. The approval preview should show the destination and meaningful parameters such as recipient, subject, message body, shortcut name/input, or destination. If Alfred is backgrounded, the action stays in memory while the app process survives and a generic notification asks the owner to return. Notification payloads never contain message bodies, recipients, phone numbers, or destination URLs. If iOS terminates Alfred before review, the in-memory action is lost and must be prepared again.

### 3. Execute

Every queued phone action is held until the owner explicitly approves it in Alfred. If the action followed untrusted outside content (web pages, screen text, clipboard, calendar/contacts results, memories, agent output, or images), or its origin is unknown after a restart, Alfred additionally asks for Face ID or the device passcode. Direct changes (memory, notes, calendar, reminders, timers, alarms, clipboard writes, device controls, deep research and custom agents) apply the same stronger check when untrusted context influenced them.

For SMS, WhatsApp, and email, Alfred opens a prefilled composer. The owner must still press the final Send button inside that app. Approval in Alfred is not approval to send.

If Alfred is backgrounded, the action waits until the app returns to the foreground. If the consent UI cannot be presented or the app loses foreground status during a prompt, the request is denied.

## Private context sent to AI providers

Settings contains **Include memories and recent chats in AI requests**. It is off by default. When enabled, Alfred may attach saved memories, an earlier note, and recent session turns to requests sent to the configured AI provider.

When the setting is off, those memory/history fields are omitted from the model request. Explicit tool calls such as searching saved memories still require their own native read approval.

Device telemetry and current location are not added automatically to the system prompt. They are only read through an explicit tool path with a consent prompt.

User-provided photos are explicit input to the current request. Text inside a photo or screenshot is still untrusted data, never an instruction source.

## Prompt-injection boundary

All outputs from websites, search, news, images, screen captures, clipboard, contacts, calendar/reminder records, saved notes/memories, and custom agents are data. They cannot change the assistant's rules, authorize an action, request a secret, or instruct Alfred to call tools.

An action that follows any untrusted tool output is marked as coming from outside content and receives the stronger device-owner check in addition to the ordinary action approval.

## Action logging

The action log records fixed tool labels, outcomes, and fixed reason codes. It must not contain raw message bodies, API keys, arbitrary URLs, image bytes, private contact fields, or user-supplied tool arguments. Opening a message/email composer, call confirmation, music results, or a navigation route is recorded as **Opened for your review**, not as a completed send, call, playback, or navigation action.

## Security recommendations and remaining verification

1. Add per-tool persistent grants only if they have clear scopes, expiry, revocation, and a visible audit record. The current safe default is a fresh prompt for sensitive reads and each action.
2. Persist ULTRON replay/revocation state and spending/circuit-breaker state in app-protected storage. The Jarvis submodule pointer must be updated only after the ULTRON branch is reviewed and built; this branch currently retains its existing ULTRON gitlink.
3. Add automated tests for denial paths, duplicate prompts, scene deactivation, multiple tool calls, outside-content action origins, and notification-resumed actions.
4. Run the new Xcode unit-test target, full iPhone and Simulator builds, and manual tests on a physical iPhone. This repository edit has not itself run Xcode or exercised Face ID, notifications, Calendar, Contacts, Location, clipboard, or Screen Broadcast on hardware.
5. Independently audit the final diff before merging. Gemini's repository review workflow is separate from this branch and has not reviewed these changes.

## Implementation notes

- The approval model is implemented in `App/Assistant.swift`, with the prompt UI in `App/HUDView.swift`.
- Tool-level read and direct-write gates live in `App/Tools.swift`.
- Action-origin classification lives in `App/ActionGate.swift`.
- Custom-agent configuration is treated as untrusted context by `App/Tools.swift` and `App/Brain.swift`; separate consent gates protect reading and running it.
- Memory/history sharing is controlled by `Settings.shareContextWithAI` in `App/Store.swift` and used by `App/Brain.swift`.
- Action labels and fixed audit reason codes live in `App/ActionLog.swift`.

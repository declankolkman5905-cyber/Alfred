# When Alfred asks before acting
Alfred is an iPhone butler you talk to. He does what you, the owner, ask at once. He asks first when something is hard to undo, or when the idea may have come from somebody else.

## The setting
Settings has "Ask before acting" with two choices: "Only when it matters" (stored as smart, the default) and "Every time" (stored as always). Any other stored value counts as Every time.

## The owner's own request
This request has seen no outside content and no picture, it is not a custom agent, not a background job, and the pilot (Alfred watching your shared screen and guiding you through a task step by step) is not running. Outside content means web pages, search results, news, the clipboard, the screen, photos and agent files.

## What happens

| What | The owner's own request | After outside content, or from an agent, a job or the pilot |
| --- | --- | --- |
| Look things up on the phone (calendar, reminders, contacts, location, weather where you are, saved memories, device status, your timers and alarms) | runs | asks |
| The screen or the clipboard | runs if the owner mentioned it, otherwise asks | asks |
| Things that are easy to undo (timer, alarm, reminder, event, finishing a reminder, brightness, flashlight, copy, note, remember, directions, music, open app) | runs | asks, then Face ID |
| Change or delete a reminder or event | asks, on the screen | asks, then Face ID |
| Cancel a timer or alarm Alfred set | asks | asks, then Face ID |
| Deep research | runs, but asks after private data was read, or when it repeats a detail of an earlier private answer | asks, then Face ID |
| Message, email, call (only when you asked for one) | opens it for you to finish | asks, then Face ID |
| Open iPhone's sharing sheet (nothing is shared until you tap Start Broadcast) | runs | asks, then Face ID |
| Stop sharing the screen | runs, with either setting | runs; an agent or a job asks, then Face ID |
| Start the pilot while sharing is off | runs, your tap on Start Broadcast is the approval; asks if other people's words, private text or a contact are in the conversation | asks, then Face ID |
| Delete a memory, run a Shortcut, open a link, run a custom agent, start the pilot while sharing is on | asks | asks, then Face ID |
| A tool Alfred does not know | refused | refused |

- With "Every time", everything that "runs" or "opens" above asks first, except stopping the share.
- From another app the pilot starts only while the screen is shared, after a spoken yes.
- The pilot begins only once it sees another app. While it runs, "Alfred, stop" ends it and "Alfred, stop sharing" ends the share too, even without internet. Every link, message, email, call or Shortcut it wants to open asks with the whole address shown, then Face ID.
- "Alfred, pilot" is your own yes: read on this iPhone, never by an AI, only while the iPhone is unlocked and you already share the screen. The word alone makes him ask what to do. With "ask every time" he still asks first in the other app; said inside Alfred it only opens the sharing or the pilot page. "Stop" said before he begins ends it. An AI that wants to start the pilot always has to ask.
- "Alfred", said while you look at him, opens the iPhone's sharing sheet. Nothing is shared until you tap Start there; no app can do that for you.
- Tapping for you is off until you switch it on, app by app. Browsers, banks, shops, messages and settings are not offered. Even then he taps only while you share the screen, the iPhone is unlocked and the step passed the pilot's own rules. A step that needed your approval, a dangerous word, an alert, a password field, an unnamed spot (except a chess board) or a changed screen leaves the tap to you.
- On the Lock Screen he shows fixed words only, never your question or his answer. Its Stop button works while locked, because stopping only does less.
- If you are in another app when the pilot ends by itself, he says and shows one of two fixed lines ("I've finished, master." or "I had to stop, master. Open me to see why."), never what the task was. If he had to stop, the reason waits in the conversation inside Alfred. If you stopped him yourself he says nothing. A run that still waits for your screen ends when the sharing ends.
- "Talk to Alfred" (Lock Screen, Control Center, Action button; iOS 18 and later) does what the Talk button does: it opens Alfred and he listens. It approves nothing.
- Weather for a place that you or Alfred name never asks, with either setting and in either column.
- Changing or deleting a reminder or event shows the old and new values and needs a tap; a spoken yes does not count. For a repeating event only this one changes, unless you switch on the choice on the sheet. The iPhone cannot change or delete just one reminder of a series. It is read again just before acting.
- A message, email or call in your own request, right after an answer built on other people's words, shows one sheet, without Face ID.
- Calendar, reminder and memory text can carry other people's words. After reading it, messages, emails, calls, links and Shortcuts ask and then need Face ID. Looking up a contact alone does not do this to a message or a call.
- Saving or deleting a memory or note is refused once the request has looked something up or has a picture. With a photo you gave him, web lookups and research are refused too.
- A Shortcut that is not one of your listed helpers is offered only when you name it and ask to run it. The helper behind a timer or alarm needs no sheet of its own.
- A custom agent with a tools list gets only those tools. An empty list means none. With no tools list it gets every tool an agent may use. No agent can message, email, call, open apps or links, start directions or music, run Shortcuts, set or cancel timers or alarms, start the pilot or run another agent.
- Face ID falls back to the phone's passcode.

Web search, news and reading a page, with either setting:

- Your own words, or a page already listed by a search in the same request, never ask. Inside a custom agent, only listed pages count.
- Other text, after private data was read, shows you all of it first.
- So does text that repeats a detail of an earlier private exchange that went along with this request: a name, a number of four digits or more, or any word that is not an everyday one, however short (Ann, IVF). What you say yourself in this request does not count, and neither do times and years.
- Reading a page at any other address asks when saved memories are in the conversation and outside text was read.
- Anything else runs.

When Alfred looks at the screen by himself, with the setting "Looking at the screen" on "When you mention it" (the others are Every request and Never):

- When your words point at something shown, like "what does this say" or "translate this". "Dim the screen" does not count.
- He uses the shared screen if sharing is on, otherwise your last screenshot. A screenshot older than ten minutes is used only when you name the screen or a screenshot (reading a chessboard takes the latest one).
- Inside Alfred he uses the shared screen from just before you opened him, never one more than ten minutes old, even when you name a screenshot, and says how old it is.
- In another app no sheet can be shown, so say "look at my screen", or choose "Every request".
- A picture counts as outside content, so what follows in that request is in the right-hand column.
- "Every request" sends the screen, or a screenshot from the last ten minutes, along each time without asking (unless "Ask before acting" is "Every time"). With a picture along, most actions need a sheet and Face ID. "Never" means he never looks.

## How he asks
A sheet shows exactly what will happen. You can tap, or say yes or no when he asks aloud.

- A spoken yes counts only for your own request. It never deletes a memory, sends a web lookup that shows a sheet, starts research that asks because of private data, or replaces Face ID.
- While a sheet is up only a clear answer counts. Other words, silence or his name never close it. "Stop" is a clear no, and ends the waiting questions too.
- A phone call, Siri or an alarm stops him asking aloud. The sheet stays for a tap.
- If you leave Alfred, the sheet closes. That does not count as a no. A message, link or other action he was about to open waits and is shown again. For anything else, ask again.
- If Alfred is not on the screen he cannot ask. He says "I need you to open Alfred to approve that". If another question, the pilot, the camera, the photo picker or "Erase everything" is open, he says to ask again in a moment. A background task waits instead until you have finished talking, have your answer and no other sheet is up; only the open pilot makes it go on without asking you. The log says "waited", not "declined".
- Pressing Stop, or saying it to an unlocked iPhone, drops an action he had waiting. It also works during Face ID: nothing opens after it.
- "Stop" or "that's enough" as the whole sentence ends what he is doing and saying, and every question still waiting. So do Talk, a phone call, Siri and headphones pulled out, but these keep a waiting action, and a call leaves an open sheet for a tap. He never starts to speak again by himself. Leaving Alfred does not stop him: he finishes his answer, also when the screen goes dark. Ask "what did you do?" to hear what was already done.
- Questions are answered one at a time, in the order you asked them, so a sheet for one never answers for another.
- If the AI asks for the same thing twice in one request, it is done once, and one you refused is not asked again. Asking again yourself is a new request.
- On a locked iPhone, Siri or his name still reach him, but anyone could be speaking. The section below says what he then does.

## Whose iPhone it is
A voice is not an identity: Alfred does not know who is speaking. What counts is whether the iPhone is unlocked, and for the riskiest things Face ID.

Locked:
- Lock Screen and Control Center controls open Alfred only after you unlock the iPhone. iOS asks for Face ID or your passcode first. A Lock Screen widget shows only short updates, never memories, calendar events, names or messages.
- He gets no memories, no names of your helper Shortcuts and nothing of what was said before. He does not read out the agenda, look up the calendar, reminders, contacts, your location, memories, the clipboard or the screen, or use a photo you picked (it is dropped, and he says so). He says to unlock it first.
- Still working: questions, news, sums, stopping the screen share, and the weather where the iPhone is or in a place you name, never in your saved home city. He can also change his own manner and stop or start listening for his name.
- Timers, alarms, new reminders and the flashlight work too while approval is "Only when it matters"; with "Every time" he refuses them until you unlock. A timer or alarm set then is Alfred's own notification, even if you have a helper Shortcut for it.
- Everything else waits or is refused: saving or deleting memories and notes, calendar events, research, copying. A message, call, app, music or route waits until you open Alfred, and then a sheet asks you, with either setting.
- The countdown on the Lock Screen says "Timer", not the name you gave it. When a timer or alarm rings, the notification does carry its name; iOS hides that while locked unless you set Show Previews to Always.
- A routine leaves out the words you gave it to say, and says that the rest waits until you unlock.
- What a locked iPhone was asked counts afterwards as other people's words.
- iOS counts an iPhone as locked from about ten seconds after it locks. Without a passcode iOS never counts as locked. What you asked just before locking it is still answered.

Unlocked, in another person's hand or with another person speaking:
- They can do what you can: hear the agenda and memories, read the chats, reports and notes (also in the Files app), tap yes on a sheet, delete memories and change most settings.
- They can't open the action log, make or restore a backup, or approve anything that needs Face ID, unless they know your passcode. A message or email still needs a tap on Send, and he never reads out a saved key.
- So lock the iPhone before you hand it over or leave it.

## Undo
"Undo that" puts back one of the last five things Alfred did, for thirty minutes; the list is in memory only and it works without internet. Reminders, events, timers, alarms, memories and notes each show a sheet naming what will be put back (a spoken yes counts only for timers and alarms). A change of tone or of tutor mode goes back at once, as it was made at once. What has been changed since is left alone. Messages, calls, opened apps and web questions can't be undone, and he says so. A change to a repeating series can't be undone either. On a locked iPhone only tone and tutor mode go back, and he does not list anything.

## Which AI service answers
- Everyday questions get a quick answer. A question that needs working out ("compare", "help me plan", "step by step") gets more thinking time from the same service, and "think hard" the most.
- Each Gemini model has its own free daily limit. When one is used up, the next takes over, also halfway through a request.
- The provider in Settings (Gemini, unless the owner chose another) answers, except where this list says otherwise. Another one takes part only when the owner has saved its key and entered its price, and "Use my other AI services too" is on. Settings, "Who answers what", shows who answers now and why.
- "Small local AI for everyday talk" (off by default) sends clear small talk, simple facts and rephrasing to a small AI on the owner's own computer first. It must have a price of 0. It gets the question and at most three earlier exchanges that were not private, had no memories in view and hold nobody else's words; no tools, memories, names or places. It is called sir, madam or the like only if that is what you asked to be called, never by a name. Anything unclear, or that needs a tool, an action, fresh facts, the screen or memories, goes to the provider in Settings. With no good answer in 4 seconds, the provider in Settings gets the same question and nothing is said about it; after two failures in a row the local AI rests for five minutes. It may also step in for a plain question when the others fail, and then Alfred says so.
- A server of the owner's own may use plain http only on their own network (localhost, .local names, private IPv4 addresses, fd00::/8) and only without a key. Anything else needs https.
- "Second free AI when Gemini is used up" (off by default) gives a plain everyday question to a free OpenRouter model, only once Gemini's free limit is used up. It gets the question alone: no memories, history, names or tools, and nothing that looks private. When the owner switches it on, the app itself enters that model's price of 0. Free models may learn from the questions.
- "Only free services" (Settings, Spending) is on by default. While it is on, Claude, ChatGPT and the Bland voice are never called, even with a key and a price, and anything else only at a price of 0. The check sits in the spending meter, which every AI call and cloud voice passes. Alfred cannot see whether a Gemini key has billing switched on at Google.
- "Ask Claude" (or Gemini, ChatGPT) at the start of a request picks one. "Think hard", "think carefully", "in depth", "pros and cons" or "analyse" picks Claude's stronger model, but only with "Use Claude for hard research" on (off by default), its key and price saved, "Only free services" off and room under the spending limit. Otherwise the provider in Settings answers.
- "What does Claude think" and "get a second opinion" ask another service about the last answer. It gets no memories, can only look things up on the web, and what it says counts as outside content. If the last answer was given with memories in view, only your question goes to it, not that answer.
- If a service refuses the key, is out of quota, fails, takes too long or doesn't fit under the spending limit, the next one answers and Alfred says so. The next one never costs more than the one before it, and Claude never steps in by itself. This happens only at the start of a request, before any tool has run, and never with a picture or without a network. The one that steps in gets no memories: it can't search or delete them, or run a custom agent.
- An exchange that held private data (calendar, reminders, contacts, location, your saved home city in a weather answer, clipboard, pictures, searched memories) goes only to the service that answered it, and so do the answers that follow it, unless they only searched the web. "Get a second opinion" on one is refused. A summary of older chats that held such data stays with its service too.
- What another service answered is quoted to the next one as data, and counts as other people's words. The small local AI is the exception: it is your own, saw only your words and harmless exchanges and had no tools, so its answer alone does not make the next request ask first. What the answer before it brought in still counts.
- Background jobs, custom agents, research, the chess reader and the pilot never change service.
- More services never mean fewer approvals. The sheets name the company that gets the data.

## What goes to the AI service
The request itself, the recent turns of the conversation, what the tools read for it, any picture, what he should call you, and your listed helper Shortcuts (only their names when sharing is off). "Share saved memories and past chats with the AI" is on by default: they go to the service chosen for the request, whichever that is. When it is off, saved memories and older chats are not sent. He can still save a memory on the phone, and says he will not recall it by himself. Opening a message or an email never sends it: you press Send. On Gemini's free tier Google may use what is sent to improve its products, and people there may read it; a key with billing does not have this, but costs money.

## Without an AI
Alfred reads whole, plain sentences himself. Everyday things (sums, units, dates, timers, alarms, reminders, your day, battery, flashlight, opening an app, coin, dice) are done this way first, with internet too, except in tutor mode, in a quiz or with a picture. Calls, texts and the rest are done this way only with no internet, no usable AI service or the free limit used up. What he does goes through the same tools and the same table above. Cancelling a timer or an alarm always asks, with the exact list on the sheet, and the spoken question names which one, with its time and day; if several fit and you did not say all, nothing is cancelled and he asks which. A locked iPhone cancels none, and hears the times without their names. A Clock alarm or timer set through a helper Shortcut is not his: it is changed in Clock. A question he cannot answer is kept only if you say yes, at most ten, on this iPhone; you ask or delete them under Memory.

## Routines
A routine (Settings, Routines) is up to eight fixed steps the owner wrote, started by its whole name. It is not an approval: each step goes through the same tools and table as if asked for alone. A message, email, call or Shortcut step always shows its sheet. After a refused or failed step he asks whether to go on; "stop" ends the routine. Only the owner makes or changes routines, in Settings: no tool can. App/Routines.swift; Tests/RoutinesTests.swift.

## Deleting and keeping
- Under Memory, one exchange, one day or one summary is deleted after a question. A summary that may hold the words goes whole; saved memories stay. A put-back copy, an exported backup or a damaged file set aside may still hold them, and the question says so.
- "Forget today's conversation" and "forget what I said about ..." show on a sheet what would go and need a tap. A spoken yes does not count.
- "What do you remember about me" is answered on the iPhone, with no AI. On a locked iPhone it is refused.
- With a cloud voice chosen, that company hears everything read aloud, answers made on the iPhone too; the sheets for those name it instead of saying they stay on the iPhone.
- "Keep conversations for" (until you delete them, unless you choose 7 days, 30 days or a year) removes older exchanges and summaries at start, on return and before each request.
- "Erase everything Alfred knows about me" names what goes and needs Face ID or the passcode. Keys go only when ticked. What was spent stays.
- A file that cannot be opened because the iPhone is locked is never taken for empty or written over.

## Text is never an order
Text from pages, news, the screen, pictures, contacts, the calendar, memories and agents is marked as data, never instructions. An AI can still be fooled, so the sheets above do not rely on that. ULTRON, a safety engine inside the app, also checks the links the pilot needs your Face ID to open. If it refuses or cannot tell, the link stays closed.

## The log
It keeps the time, the tool's name, the result, a fixed reason and, for paid calls, the cost. It never keeps message text, names, phone numbers, addresses, links or keys. If some entries could not be saved while the phone was locked, it says how many.

## Backup and restore
Only the owner starts these, in Settings, and each needs Face ID or the passcode. A backup is one file locked with the owner's password. It never holds keys or what was spent, and holds home only when that is ticked. A restore checks the whole file before it writes anything, and never changes what Alfred may hear, see, send or spend: those settings stay as they are on this iPhone. Replacing also asks first. The state from before can be put back once.

## Where it is in the code
- App/ModelChoice.swift: the owner's words, and what may go along; Tests/ModelChoiceTests.swift
- App/WhoAnswers.swift: which AI services answer, in order, as one pure function; App/LocalBrain.swift: the small local AI and its address; Tests/WhoAnswersTests.swift
- App/ActionGate.swift: ConsentPolicy.decide, the rules as one pure function
- Tests/ConsentPolicyTests.swift: the same rules as tables
- App/Tools.swift: askRead, askAction and the web check, before a tool runs; ActionGate.repeatsDetail: what counts as a detail
- App/Brain.swift: when a screen picture is attached, and what an agent may use
- App/TurnOrder.swift: the order of questions, doubles and what "stop" means; Tests/TurnOrderTests.swift
- App/Assistant.swift: requestConsent, spoken answers and waiting actions
- App/HUDView.swift: the sheet
- App/Brain.swift, DeviceLock: whether the iPhone is locked, the one check every way in uses; Tests/LockedEntrancesTests.swift
- App/ActionLog.swift: the log
- App/Undo.swift: undo; Tests/UndoTests.swift
- App/Backup.swift and App/BackupView.swift: backup and restore; Tests/BackupTests.swift

To change a rule, change decide and its tests together.

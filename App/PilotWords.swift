import Foundation

/// "Alfred, pilot": the owner's own command. It is read on this iPhone, never by an AI, so no page or message can say it.
enum PilotWords {
    /// `t` as Assistant.nameless() leaves it. "" is the word alone, otherwise what to do; nil is another request.
    static func goal(_ t: String) -> String? {
        let start = "(?:(?:start|begin) )?(?:the |my )?(?:screen )?pilot(?: (?:mode|now|here|this|it|for me|my screen))?"
        if OfflineParser.matches("(?:\(start)|take over(?: (?:here|now|for me))?|tap for me(?: (?:here|now))?)", t) != nil { return "" }
        return OfflineParser.matches("\(start) (?:and|to) (.+)", t)?[1]
    }

    static func declines(_ t: String) -> Bool {
        OfflineParser.matches("(?:no|nothing|never ?mind|forget it|not now)(?: thanks| thank you)?", t) != nil
    }

    /// What he says as he begins, so the owner knows who taps. `allowed`: the switch is on and an app is chosen.
    static func opening(allowed: Bool, helper: Bool) -> String {
        if !allowed { return "I'll show you where, master, and you tap. Letting me tap is a switch in my settings." }
        if !helper { return "The tapping helper isn't running, master, so I'll show you where and you tap." }
        return "Very good, master, I'll see to it. Say stop whenever you like."
    }
}

extension Assistant {
    /// The command is the yes: it is the owner's own, over a screen they already share. Whoever asks to be asked every time still is.
    func pilotByWord(_ goal: String) {
        guard !DeviceLock.isLocked else { return answer(DeviceLock.line) }
        guard roamingPilot == nil, !pilotOpen else { return answer("The pilot is already open, master.") }
        let state = SharedScreen.state
        if state.isImpossible { return answer(state.line) }
        let goal = String(goal.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(120))
        guard AppAway.isAway else { return pilotFromHere(goal, sharing: state.isRunning) }
        guard state.isLive else { return answer("I can't see your screen yet, master. Open me, say pilot, and start the sharing.") }
        if goal.isEmpty { return askForGoal() }
        let t = turn
        phase = .thinking   // so that "stop" and a tap on his face end it already now
        Task { @MainActor in
            if self.settings.approvalMode != "smart" {
                let yes = await self.requestConsent(title: "Shall I look at your screen, master, and help with: \(goal)?", message: "The pilot may read on-screen information that you choose to share.",
                                                    approveTitle: "Open pilot", phase: .approving, spokenYes: true, aloudOnly: true)
                guard self.turn == t else { return }
                guard yes else { return self.answer("Very good, master. I'll leave it.") }
            }
            if HandLink.shared.mayTry { await HandLink.shared.check() }
            // Looking for the helper took a moment. Whoever said stop meanwhile has the last word.
            guard self.turn == t else { return }
            guard SharedScreen.state.isLive, !DeviceLock.isLocked, self.startRoaming(goal: goal) else { return self.answer("I can't see your screen any more, master.") }
            ActionLogStore.shared.record(tool: "start_pilot", outcome: .done, code: "ok")
            self.answer(PilotWords.opening(allowed: HandLink.shared.mayTry, helper: HandLink.shared.answers))
        }
    }

    /// Said while looking at Alfred. The word alone only gets the sharing going: what to do is asked in the other app.
    private func pilotFromHere(_ goal: String, sharing: Bool) {
        if goal.isEmpty {
            guard !sharing else { return answer("Go to the app you mean, master, and say my name and pilot there.") }
            answer("Start the sharing, master, go to the app you mean, and say my name and pilot there.")
            return shareScreen()
        }
        answer(sharing ? "Here is the pilot, master." : "Start the sharing, master, and go to the app you mean.")
        pilotRequest = PilotRequest(goal: goal, sharesFirst: !sharing)
    }
}

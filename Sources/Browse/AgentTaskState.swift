import SwiftUI

extension Agent {
    enum TaskState: Equatable {
        case idle, starting, working, answer, approval, finished, stopped, interrupted(String), signedOut(AgentSignIn), missing

        var signIn: AgentSignIn? {
            if case .signedOut(let target) = self { return target }
            return nil
        }

        var words: String {
            switch self {
            case .idle: return "Ready to help"
            case .starting: return "Connecting…"
            case .working: return "Working"
            case .answer: return "Needs your answer"
            case .approval: return "Needs your approval"
            case .finished: return "Finished"
            case .stopped: return "Ready to continue"
            case .interrupted: return "Interrupted"
            case .signedOut(let target): return target.title
            case .missing: return "graff isn't installed"
            }
        }
    }

    var taskState: TaskState {
        if let asking { return asking.isQuestion ? .answer : .approval }
        switch phase {
        case .starting: return .starting
        case .working: return .working
        case .broken(let why): return .interrupted(why)
        case .signedOut(let target): return .signedOut(target)
        case .missing: return .missing
        case .ready, .asleep:
            switch outcome {
            case .finished: return .finished
            case .stopped: return .stopped
            case .signIn(let target): return .signedOut(target)
            case .interrupted(let why): return .interrupted(why)
            case nil: return .idle
            }
        }
    }

    func signInDetail(_ target: AgentSignIn) -> String {
        if target == .chatGPT {
            if chatGPTLogin != nil { return "Finish signing in to ChatGPT in your browser." }
            if loginFailed { return "Couldn’t confirm access. Try again or reconnect." }
        }
        return target.detail
    }

    var currentAction: String {
        if let running = entries.last(where: { $0.kind == .tool && ["pending", "in_progress"].contains($0.status) }) {
            return running.text
        }
        return entries.last?.kind == .reply ? "Writing the response…" : "Preparing the next step…"
    }
}

/// A persistent place to see why work paused and what can happen next.
struct AgentTaskStateView: View {
    @ObservedObject var agent: Agent
    var showFinished = true
    let focus: () -> Void
    var onOpenSettings: (() -> Void)? = nil
    var onReportProblem: (() -> Void)? = nil
    var onReviewApproval: (() -> Void)? = nil

    @State private var dismissedFinished = false

    private var state: Agent.TaskState { agent.taskState }

    private var needsBanner: Bool {
        switch state {
        case .answer, .approval, .interrupted, .stopped, .signedOut, .missing:
            return true
        case .finished:
            return showFinished && !dismissedFinished && !agent.entries.isEmpty
        case .idle, .starting, .working:
            return false
        }
    }

    private var shouldShow: Bool {
        needsBanner && (!agent.entries.isEmpty || state == .missing || state == .approval || state == .answer)
    }

    var body: some View {
        Group {
            if shouldShow {
                HStack(alignment: .center, spacing: 9) {
                    if state == .working || state == .starting || agent.chatGPTLogin != nil {
                        Ring(size: 10)
                    } else {
                        Image(systemName: icon)
                            .font(.system(size: 11))
                            .foregroundStyle(state == .finished ? Color.green : Palette.muted)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(agent.billingIssue ? "Model billing" : state.words).fontWeight(.medium)
                        if let detail {
                            Text(detail).font(.system(size: 11)).foregroundStyle(Palette.muted)
                                .lineLimit(agent.billingIssue ? 5 : 2).help(detail)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    action
                }
                .font(.system(size: 12))
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, state == .finished ? 3 : 10)
                .background(Palette.ink.opacity(0.025), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityElement(children: .contain)
            }
        }
        .onChange(of: state) { _, next in
            if next != .finished { dismissedFinished = false }
        }
    }

    private var detail: String? {
        switch state {
        case .working: return agent.currentAction
        case .answer, .approval: return agent.asking?.title
        case .interrupted(let why): return why
        case .finished: return nil
        case .missing: return "Install graff or choose it in Settings › Agent."
        case .signedOut(let target): return agent.signInDetail(target)
        case .stopped:
            if agent.queue.isEmpty { return "Send a follow-up when you're ready." }
            return agent.queueHeld ? "Queued follow-ups are held until you send or resume." : "Queued follow-ups wait for your next send."
        default: return nil
        }
    }

    private var icon: String {
        switch state {
        case .working: return "ellipsis.circle"
        case .answer: return "bubble.left"
        case .approval: return "hand.raised"
        case .finished: return "checkmark.circle"
        case .stopped: return "pause.circle"
        case .interrupted: return "exclamationmark.circle"
        case .missing: return "exclamationmark.triangle"
        case .signedOut: return "person.crop.circle"
        default: return "person.crop.circle"
        }
    }

    @ViewBuilder private var action: some View {
        switch state {
        case .working: control("Stop") { agent.stop() }
        case .answer: control("Answer") { focus() }
        case .approval:
            HStack(spacing: 8) {
                if let ask = agent.asking {
                    control("Cancel") { agent.answer(ask, with: nil) }
                }
                control("Review") { (onReviewApproval ?? focus)() }
            }
        case .interrupted where agent.billingIssue:
            AgentBillingActions(agent: agent)
        case .interrupted:
            HStack(spacing: 8) {
                if let onReportProblem {
                    control("Report", action: onReportProblem)
                }
                control("Reconnect") { agent.reconnect() }
            }
        case .missing:
            HStack(spacing: 8) {
                if let onOpenSettings {
                    control("Settings…", action: onOpenSettings)
                }
                control("Retry") { agent.restart() }
            }
        case .signedOut(let target):
            if agent.chatGPTLogin != nil {
                control("Cancel") { agent.cancelSignIn() }
            } else {
                control("Sign in") { agent.signIn() }
                if target == .chatGPT {
                    Button { agent.reconnect() } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.muted)
                    .accessibilityLabel("Reconnect")
                    .help("Already signed in? Reconnect this chat")
                }
            }
        case .finished:
            HStack(spacing: 8) {
                control("Follow up") { focus() }
                Button { dismissedFinished = true } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Palette.muted)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss finished status")
            }
        case .stopped:
            HStack(spacing: 8) {
                if agent.queueHeld && !agent.queue.isEmpty {
                    control("Send queued") { agent.resumeHeldQueue() }
                }
                control("Continue") {
                    if agent.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        agent.draft = "Continue from where you stopped."
                    }
                    focus()
                }
            }
        default: EmptyView()
        }
    }

    private func control(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Palette.accent)
            .fixedSize()
            .padding(.vertical, 5)
    }
}

/// Switch from the failed chat without opening another tab or sending
/// anything until the person explicitly retries the request.
struct AgentBillingActions: View {
    @ObservedObject var agent: Agent
    @State private var showing = false

    var body: some View {
        HStack(spacing: 8) {
            Button("Billing…") { showing = true }
            Button("Retry") { agent.retryBilling() }
                .disabled(agent.waitingForTab)
        }
        .fixedSize()
        .buttonStyle(.plain)
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(Palette.accent)
        .sheet(isPresented: $showing, onDismiss: { ModelBilling.shared.cancel() }) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Model billing").font(.headline)
                    Spacer()
                    Button("Done") { showing = false }.keyboardShortcut(.cancelAction)
                }
                if let browser = AgentTools.shared.browser {
                    ModelBillingCard(browser: browser, inline: true)
                }
            }
            .frame(width: 540)
            .padding(18)
        }
    }
}

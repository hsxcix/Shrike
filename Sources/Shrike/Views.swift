import SwiftUI
import AppKit

@main
struct ShrikeApp: App {
    @StateObject private var state = AppState()

    init() {
        let args = CommandLine.arguments
        if args.contains("--routetest") {
            NSApplication.shared.setActivationPolicy(.prohibited)
            let i = args.firstIndex(of: "--routetest")!
            let root = i + 1 < args.count ? URL(fileURLWithPath: args[i + 1]) : nil
            Task { @MainActor in await AppState.runRouteTest(root: root); exit(0) }
            return
        }
        if let i = args.firstIndex(of: "--learned") {
            let root = i + 1 < args.count ? URL(fileURLWithPath: args[i + 1]) : nil
            Lesson.printAll(root: root); exit(0)
        }
        if let i = args.firstIndex(of: "--selftest"), i + 1 < args.count {
            NSApplication.shared.setActivationPolicy(.prohibited)
            let root = i + 2 < args.count ? URL(fileURLWithPath: args[i + 2]) : nil
            Task { @MainActor in
                await AppState.runSelfTest(prompt: args[i + 1], root: root)
                exit(0)
            }
            return
        }
        // Started as a bare executable: make it a regular app with a Dock icon and focus.
        // No forced activation: Spotlight/Dock launches come to the front as usual,
        // `open -g` (build.sh --bg) starts in the background without stealing focus.
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup("Shrike") {
            ContentView().environmentObject(state)
                .frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 1100, height: 760)
    }
}

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @StateObject private var draft = TaskDraft()

    var body: some View {
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 180, ideal: 220)
        } detail: {
            VStack(spacing: 0) {
                if let problem = state.claudeProblem { Banner(text: problem) }
                Timeline(pinToDraft: draft.pin)
                Divider()
                InputBar(draft: draft)
            }
            .navigationTitle(title)
            .navigationSubtitle(state.routerStatus)
            .toolbar {
                // Wide liquid-glass engine selector in the middle of the title bar
                ToolbarItem(placement: .principal) { EngineMenu() }
                Toolbar()
            }
        }
    }

    var title: String {
        guard let sel = state.selectedTopic, sel != Topic.all else { return "All topics" }
        return Topic(slug: sel, count: 0).displayName
    }
}

// MARK: Sidebar

struct Sidebar: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        List(selection: $state.selectedTopic) {
            Label("All", systemImage: "square.stack").tag(Topic.all)
            Section("Topics") {
                ForEach(state.topics) { t in
                    HStack {
                        Label(t.displayName, systemImage: t.slug == Topic.inbox ? "tray" : "number")
                        Spacer()
                        if t.count > 0 { Text("\(t.count)").foregroundStyle(.secondary).monospacedDigit() }
                    }
                    .tag(t.slug)
                }
            }
        }
    }
}

// MARK: Timeline

struct Timeline: View {
    @EnvironmentObject var state: AppState
    let pinToDraft: (String) -> Void
    static let bottom = "timeline-bottom"

    var body: some View {
        let cards = state.visibleCards
        ScrollViewReader { proxy in
            ScrollView {
            VStack(spacing: 0) {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if cards.isEmpty { EmptyHint() }
                    ForEach(cards) { card in
                        CardView(card: card, showTopic: state.selectedTopic == Topic.all, pinToDraft: pinToDraft).id(card.id)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)   // top/bottom = gap between the cards
                // Anchor below the padding (no stack spacing), so the last card shows its margin
                Color.clear.frame(height: 0).id(Self.bottom)
            }
            }
            .onChange(of: state.jumpTarget) { _, id in
                guard let id else { return }
                withAnimation { proxy.scrollTo(id, anchor: .top) }
                state.jumpTarget = nil
            }
            .onChange(of: cards.last?.id) { _, _ in
                withAnimation { proxy.scrollTo(Self.bottom, anchor: .bottom) }
            }
            .onChange(of: cards.last?.steps.count) { _, _ in
                proxy.scrollTo(Self.bottom, anchor: .bottom)
            }
            .onAppear {
                // Lazy layout settles over a few passes at launch: scroll again once it has
                proxy.scrollTo(Self.bottom, anchor: .bottom)
                for delay in [0.1, 0.35] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { proxy.scrollTo(Self.bottom, anchor: .bottom) }
                }
            }
        }
    }
}

struct EmptyHint: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "bird").font(.system(size: 40)).foregroundStyle(.tertiary)
            Text("Just type below. Shrike picks the topic and the context.")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 120)
    }
}

struct CardView: View {
    @EnvironmentObject var state: AppState
    let card: TaskCard
    let showTopic: Bool
    let pinToDraft: (String) -> Void
    @StateObject private var ui = Box(false)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Text(card.prompt).font(.body.weight(.semibold)).textSelection(.enabled)

            if card.isRunning {
                running
            } else {
                if !card.answer.isEmpty {
                    Text(markdown(card.answer)).textSelection(.enabled)
                        .foregroundStyle(card.status == .failed ? .red : .primary)
                }
                facts
            }

            if !card.steps.isEmpty || !card.follows.isEmpty || lesson != nil {
                DisclosureGroup(isExpanded: $ui.value) { details } label: {
                    Text("Details").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(
            state.highlighted.contains(card.id) ? Color.accentColor : Color.primary.opacity(0.08),
            lineWidth: state.highlighted.contains(card.id) ? 2 : 1))
        .animation(.easeOut(duration: 0.3), value: state.highlighted.contains(card.id))
        .contextMenu { menu }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(card.createdAt, format: .dateTime.day().month().hour().minute())
            if showTopic { Text(Topic(slug: card.topic, count: 0).displayName).padding(.horizontal, 6).background(Capsule().fill(.quaternary)) }
            if !contextCards.isEmpty {
                Button { state.showContext(of: card) } label: {
                    Label(contextCards.count == 1 ? "1 card" : "\(contextCards.count) cards", systemImage: "arrow.uturn.backward")
                        .padding(.horizontal, 6).background(Capsule().fill(.quaternary))
                }
                .buttonStyle(.plain)
                .help("Context used:\n" + contextCards.map { "• " + ($0.title.isEmpty ? String($0.prompt.prefix(70)) : $0.title) }.joined(separator: "\n")
                      + "\nClick to show them.")
            }
            Spacer()
            statusBadge
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private var statusBadge: some View {
        switch card.status {
        case .routing: Label("routing", systemImage: "arrow.triangle.branch")
        case .running:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Button("Stop") { state.cancel(card.id) }.buttonStyle(.link)
            }
        case .done: Label(doneText, systemImage: "checkmark.circle")
        case .failed: Label("failed", systemImage: "exclamationmark.triangle").foregroundStyle(.red)
        case .cancelled: Label("stopped", systemImage: "stop.circle")
        }
    }

    private var doneText: String {
        var parts = ["done"]
        if card.lane == "local" {
            parts.append("Apple Intelligence")
        } else {
            if !modelName.isEmpty {
                // Show when the router learned a different model from this card's outcome
                if let l = lesson, l.tier.rawValue != card.tier {
                    parts.append(modelName + " → " + l.tier.rawValue.capitalized + " next time")
                } else {
                    parts.append(modelName)
                }
            }
            if !card.lane.isEmpty { parts.append(card.lane) }
        }
        if card.tokens > 0 { parts.append(card.tokens >= 1000 ? String(format: "%.1fk tok", Double(card.tokens) / 1000) : "\(card.tokens) tok") }
        if card.costUSD > 0 { parts.append(String(format: "≈$%.3f API-equiv.", card.costUSD)) }
        return parts.joined(separator: " · ")
    }

    /// "Haiku", or "@Haiku" when the user picked it (@ prefix or engine menu), not the router.
    private var modelName: String {
        var name = card.tier
        if name.isEmpty, !card.model.isEmpty {   // older cards: derive from the model id
            name = ["opus", "sonnet", "haiku"].first { card.model.contains($0) } ?? card.model
        }
        guard !name.isEmpty else { return "" }
        name = name.prefix(1).uppercased() + name.dropFirst()
        if ["@override", "menu"].contains(card.tierSource) { return "@" + name }
        return card.tierSource.hasSuffix("+up") ? name + " ↑" : name   // ↑ = escalated by the model itself
    }

    /// What the router learns from this card (see `Lesson`); computed, not stored.
    private var lesson: Lesson? {
        Lesson.from(card, history: state.cards.sorted { $0.createdAt < $1.createdAt })
    }

    /// Context cards that still exist (deleted ones are skipped).
    private var contextCards: [TaskCard] {
        card.follows.compactMap { id in state.cards.first { $0.id == id } }
    }

    private var running: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(card.steps.suffix(6).enumerated()), id: \.offset) { _, s in
                Text("› " + s).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
            }
            if card.steps.isEmpty { Text(card.status == .routing ? "Choosing topic and context…" : "Working…").font(.caption).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private var facts: some View {
        if !card.changed.isEmpty || !card.open.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if !card.changed.isEmpty {
                    Label(card.changed.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "), systemImage: "doc.badge.ellipsis")
                }
                ForEach(card.open, id: \.self) { Label($0, systemImage: "circle.dashed") }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            if !card.follows.isEmpty { Text("Context cards: \(card.follows.joined(separator: ", "))") }
            Text("Router: \(card.router) · Lane: \(card.lane) · Model: \(card.model.isEmpty ? card.tier : card.model) (\(card.tierSource))")
            if let l = lesson {
                Text("Learned: \(l.tier.rawValue.capitalized) · \(l.lane.rawValue) (\(l.why), weight \(Int(l.weight)))")
            }
            ForEach(Array(card.steps.enumerated()), id: \.offset) { _, s in Text("› " + s).lineLimit(2) }
        }
        .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        .padding(.top, 4)
    }

    @ViewBuilder private var menu: some View {
        Button("Pin to draft", systemImage: "pin") { pinToDraft(card.id) }.disabled(card.isRunning)
        Menu("Move to topic") {
            ForEach(state.topics.filter { $0.slug != card.topic }) { t in
                Button(t.displayName) { state.move(card.id, to: t.slug) }
            }
        }
        Button("Show transcript in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: card.raw)])
        }
        Button("Copy answer") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(card.answer, forType: .string)
        }
        Divider()
        Button("Delete card", role: .destructive) { state.delete(card.id) }.disabled(card.isRunning)
    }

    private func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

// MARK: Input, banner, toolbar

struct InputBar: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var draft: TaskDraft
    @FocusState private var focused: Bool

    var body: some View {
        let preview = draft.preview(for: request)
        let context = workingSet(preview)
        VStack(alignment: .leading, spacing: 8) {
            contextRow(context, ready: preview != nil)
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Just type…   (start with @opus, @sonnet or @haiku to pick the model)", text: $draft.text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .lineLimit(1...10)
                    .focused($focused)
                    .onSubmit(send)
                Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title) }
                    .buttonStyle(.plain)
                    .disabled(request.prompt.isEmpty)
                    .accessibilityLabel(preview == nil ? "Prepare context" : "Send")
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(14)
        .onChange(of: request, initial: true) { _, request in
            draft.refresh(request, prepare: state.prepareRoute(for:))
        }
        .onAppear {
            // The window is not key yet at onAppear: set focus again once it is
            focused = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { focused = true }
        }
    }

    private var request: DraftRequest {
        DraftRequest(text: draft.text, selectedTopic: state.selectedTopic,
                     previousCardID: state.cards.last(where: { !$0.isRunning })?.id)
    }

    private func workingSet(_ preview: RoutePreview?) -> WorkingSet {
        WorkingSet(suggestedIDs: preview?.decision.cardIDs ?? [], corrections: draft.corrections, history: state.contextHistory)
    }

    @ViewBuilder private func contextRow(_ context: WorkingSet, ready: Bool) -> some View {
        if !context.cards.isEmpty || !request.prompt.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(context.cards) { card in
                        contextChip(card, pinned: context.isPinned(card.id))
                    }
                    if !request.prompt.isEmpty, !ready {
                        ProgressView().controlSize(.mini)
                        Text("Choosing context…")
                    } else if context.cards.isEmpty {
                        Text("No context cards")
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func contextChip(_ card: TaskCard, pinned: Bool) -> some View {
        let title = card.title.isEmpty ? String(card.prompt.prefix(70)) : card.title
        return HStack(spacing: 4) {
            if pinned {
                Label(title, systemImage: "pin.fill")
                    .accessibilityLabel("Pinned: \(title)")
                    .help(title)
            } else {
                Button { draft.pin(card.id) } label: { Label(title, systemImage: "arrow.uturn.backward") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Pin \(title)")
                    .help("Pin \(title) to draft")
            }
            Button { draft.remove(card.id) } label: { Image(systemName: "xmark").padding(3) }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(title) from context")
                .help("Remove from context")
        }
        .lineLimit(1)
        .frame(maxWidth: 250)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(.quaternary, in: Capsule())
    }

    private func send() {
        let request = request
        guard !request.prompt.isEmpty else { return }
        guard let preview = draft.preview(for: request) else {
            draft.refresh(request, immediately: true, prepare: state.prepareRoute(for:))
            return
        }
        state.submit(preview, context: workingSet(preview))
        draft.reset()
    }
}

struct Banner: View {
    @EnvironmentObject var state: AppState
    let text: String
    var body: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            Text(text).textSelection(.enabled)
            Spacer()
            Button("Check again") { Task { await state.recheckClaude() } }
        }
        .padding(10)
        .background(.yellow.opacity(0.12))
    }
}

struct Toolbar: ToolbarContent {
    @EnvironmentObject var state: AppState

    static let modes = [("auto", "Auto"), ("acceptEdits", "Accept edits"), ("plan", "Plan only"), ("bypassPermissions", "Bypass (risky)")]

    var body: some ToolbarContent {
        ToolbarItemGroup {
            choice(Self.modes, current: state.permissionMode, icon: "lock.shield", help: "Claude Code permission mode for new tasks") { state.permissionMode = $0 }
            Button { NSWorkspace.shared.open(state.store.root) } label: { Image(systemName: "folder") }
                .help("Open ~/Documents/Shrike")
        }
    }

    private func choice(_ options: [(String, String)], current: String, icon: String, help: String,
                        set: @escaping (String) -> Void) -> some View {
        Menu {
            ForEach(options, id: \.0) { key, label in
                Button { set(key) } label: {
                    if key == current { Label(label, systemImage: "checkmark") } else { Text(label) }
                }
            }
        } label: {
            Label(options.first { $0.0 == current }?.1 ?? current, systemImage: icon).labelStyle(.titleAndIcon)
        }
        .fixedSize()
        .help(help)
    }
}

/// Local view state without the @State macro (the macro plugin needs full Xcode).
final class Box<T>: ObservableObject {
    @Published var value: T
    init(_ value: T) { self.value = value }
}


/// Which engine answers: Auto (Apple Intelligence routes to the right Claude model),
/// on-device only, or a fixed Claude model as an override.
struct EngineMenu: View {
    @EnvironmentObject var state: AppState

    static func name(_ engine: String) -> String {
        switch engine {
        case "local": return "Apple Intelligence only"
        case "haiku": return "Claude Haiku"
        case "sonnet": return "Claude Sonnet"
        case "opus": return "Claude Opus"
        default: return "Auto"
        }
    }

    var body: some View {
        // A plain Button opening a native NSMenu: in the toolbar a SwiftUI Menu collapses to an
        // icon-only (or empty) glass circle, a Button keeps its text and gets the glass capsule.
        Button(action: showMenu) {
            HStack(spacing: 8) {
                Image(systemName: state.engine == "local" ? "apple.intelligence" : "sparkles")
                Text(Self.name(state.engine))
                Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            .frame(minWidth: 220)
        }
        .fixedSize()
        .help("Which model answers. Start a prompt with @opus, @sonnet or @haiku to override once.")
    }

    private func showMenu() {
        let menu = NSMenu()
        let target = MenuTarget { state.engine = $0 }
        func add(_ key: String, _ title: String, _ subtitle: String, enabled: Bool = true) {
            let it = NSMenuItem(title: title, action: enabled ? #selector(MenuTarget.pick(_:)) : nil, keyEquivalent: "")
            it.subtitle = subtitle
            it.representedObject = key
            it.target = target
            it.state = state.engine == key ? .on : .off
            menu.addItem(it)
        }
        add("auto", "Auto", "Apple Intelligence picks lane and Claude model")
        add("local", "Apple Intelligence only", "Answer on-device: free, private, offline, no tools",
            enabled: AppleRouter.isAvailable)
        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Claude (always use)"))
        add("haiku", "Claude Haiku", "fast, cheapest")
        add("sonnet", "Claude Sonnet", "balanced")
        add("opus", "Claude Opus", "strongest")
        objc_setAssociatedObject(menu, "target", target, .OBJC_ASSOCIATION_RETAIN)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

final class MenuTarget: NSObject {
    let onPick: (String) -> Void
    init(_ onPick: @escaping (String) -> Void) { self.onPick = onPick }
    @objc func pick(_ item: NSMenuItem) { if let k = item.representedObject as? String { onPick(k) } }
}

import SwiftUI

/// One provider can carry models from several makers. Keep the provider
/// attached to each selection, including when searching across providers.
struct ModelProviderGroup: Identifiable {
    let id: String
    let provider: String
    let title: String
    let isPlan: Bool
    let models: [Agent.Model]
}

struct ProviderModelMenu<Controls: View>: View {
    let current: Agent.Model
    let providers: [ModelProviderGroup]
    let matches: [Agent.Model]
    let phase: Agent.Phase
    @Binding var query: String
    let choose: (Agent.Model) -> Void
    let manage: () -> Void
    let localSetup: (() -> Void)?
    let dismiss: () -> Void
    @ViewBuilder let controls: () -> Controls

    @State private var providerID: String?
    @State private var highlighted: String?
    @State private var hovering: String?
    @FocusState private var searching: Bool

    private var filtering: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var rowIDs: [String] { filtering ? matches.map(\.id) : providers.map(\.id) }
    private var selection: String? { highlighted ?? (filtering ? matches.first?.id : current.provider) }
    private var listHeight: CGFloat {
        filtering ? CGFloat(min(9, matches.count)) * 46 : CGFloat(min(9, providers.count)) * 32
    }

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted)
                TextField("Search models", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searching)
                    .onSubmit { activate() }
                    .onKeyPress(.downArrow) { move(1); return .handled }
                    .onKeyPress(.upArrow) { move(-1); return .handled }
                    .onKeyPress(.rightArrow) {
                        guard !filtering else { return .ignored }
                        activate()
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        if !query.isEmpty { query = "" } else { dismiss() }
                        return .handled
                    }
                if !query.isEmpty {
                    Button { query = ""; searching = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.muted)
                    }
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 34)
            if !filtering {
                controls()
            }
            if matches.isEmpty {
                Text(emptyMessage)
                    .foregroundStyle(Palette.muted)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            if filtering {
                                ForEach(matches) { model in
                                    ModelChoice(model: model, current: current, showRoute: true,
                                                highlighted: model.id == selection, choose: choose)
                                        .onHover { over in if over { highlighted = model.id } }
                                }
                            } else {
                                ForEach(providers) { group in
                                    provider(group)
                                }
                            }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(idealHeight: listHeight, maxHeight: listHeight)
                    .onChange(of: highlighted) { _, id in
                        if let id { reader.scrollTo(id) }
                    }
                }
            }
            Divider().padding(.horizontal, 4).padding(.vertical, 2)
            if let localSetup {
                Button(action: localSetup) {
                    HStack {
                        Image(systemName: "cpu")
                        Text(current.provider == NanoAttention.provider ? "Local model settings" : "NanoAttention")
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(Palette.muted)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 32)
                    .contentShape(Rectangle())
                }
                .background(hovering == "nano" ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 7))
                .onHover { over in hovering = over ? "nano" : nil }
                .help("Set up local models in CodeGraff")
            }
            Button(action: manage) {
                HStack {
                    Text("Manage models")
                    Spacer()
                    Image(systemName: "arrow.up.right").font(.system(size: 12)).foregroundStyle(Palette.muted)
                }
                .padding(.horizontal, 8)
                .frame(height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(hovering == "manage" ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 7))
            .onHover { over in hovering = over ? "manage" : nil }
            .help("Choose an agent, adjust reasoning and speed, or star models")
        }
        .font(.system(size: 13.5))
        .foregroundStyle(Palette.ink)
        .buttonStyle(.plain)
        .padding(6)
        .frame(width: 292)
        .frame(maxHeight: 380)
        .animation(.easeOut(duration: 0.12), value: highlighted)
        .onAppear { searching = true }
        .onChange(of: query) { _, _ in
            providerID = nil
            highlighted = nil
            hovering = nil
        }
        .onChange(of: providerID) { _, id in if id == nil { searching = true } }
        .task(id: hovering) {
            guard let hovering, providers.contains(where: { $0.id == hovering }) else { return }
            try? await Task.sleep(for: .milliseconds(220))
            if !Task.isCancelled { providerID = hovering }
        }
    }

    private var emptyMessage: String {
        if phase == .starting || phase == .asleep { return "Loading models…" }
        if case .signedOut(let target) = phase { return target.title }
        if phase == .missing { return "Agent unavailable" }
        return filtering ? "No matching models" : "No models available"
    }

    private func provider(_ group: ModelProviderGroup) -> some View {
        Button {
            highlighted = group.id
            providerID = group.id
        } label: {
            HStack(spacing: 7) {
                ProviderMark(provider: group.provider, size: 14, tinted: false)
                Text(group.title).lineLimit(1)
                Spacer(minLength: 4)
                Text("\(group.models.count)").font(.system(size: 12)).foregroundStyle(Palette.muted)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Palette.muted)
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(group.title)
        .accessibilityValue(group.models.count == 1 ? "1 model" : "\(group.models.count) models")
        .background((providerID ?? selection) == group.id ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 7))
        .onHover { over in
            if over {
                highlighted = group.id
                hovering = group.id
            } else if hovering == group.id {
                hovering = nil
            }
        }
        .popover(isPresented: Binding(
            get: { providerID == group.id },
            set: { if !$0, providerID == group.id { providerID = nil } }
        ), arrowEdge: .trailing) {
            ProviderChoices(group: group, current: current, choose: choose) { providerID = nil }
        }
    }

    private func activate() {
        if filtering {
            if let model = matches.first(where: { $0.id == selection }) ?? matches.first { choose(model) }
            else if "nanoattention".hasPrefix(query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
                localSetup?()
            }
        } else {
            providerID = providers.first(where: { $0.id == selection })?.id ?? providers.first?.id
        }
    }

    private func move(_ delta: Int) {
        let ids = rowIDs
        guard !ids.isEmpty else { return }
        let index = ids.firstIndex(where: { $0 == selection }) ?? (delta > 0 ? -1 : ids.count)
        highlighted = ids[min(ids.count - 1, max(0, index + delta))]
    }
}

private struct ProviderChoices: View {
    let group: ModelProviderGroup
    let current: Agent.Model
    let choose: (Agent.Model) -> Void
    let back: () -> Void
    @State private var highlighted: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 3) {
                Text(group.title).fontWeight(.medium)
                if let model = group.models.first, let label = model.billingLabel,
                   group.models.allSatisfy({ $0.billing == model.billing }) {
                    Text(label).font(.system(size: 12)).foregroundStyle(Palette.muted)
                }
            }
            .padding(7)
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(group.models) { model in
                            ModelChoice(model: model, current: current, showRoute: false,
                                        highlighted: model.id == highlighted, choose: choose)
                                .onHover { over in if over { highlighted = model.id } }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: CGFloat(min(10, group.models.count)) * 32)
                .onChange(of: highlighted) { _, id in if let id { reader.scrollTo(id) } }
            }
        }
        .font(.system(size: 13.5))
        .foregroundStyle(Palette.ink)
        .padding(6)
        .frame(width: 254)
        .background(Palette.ground)
        .animation(.easeOut(duration: 0.12), value: highlighted)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear {
            highlighted = group.models.first(where: { $0 == current })?.id ?? group.models.first?.id
            focused = true
        }
        .onKeyPress(.leftArrow) { back(); return .handled }
        .onKeyPress(.escape) { back(); return .handled }
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.return) {
            if let model = group.models.first(where: { $0.id == highlighted }) { choose(model) }
            return .handled
        }
    }

    private func move(_ delta: Int) {
        guard let index = group.models.firstIndex(where: { $0.id == highlighted }) else { return }
        highlighted = group.models[min(group.models.count - 1, max(0, index + delta))].id
    }
}

private struct ModelChoice: View {
    let model: Agent.Model
    let current: Agent.Model
    let showRoute: Bool
    let highlighted: Bool
    let choose: (Agent.Model) -> Void

    var body: some View {
        Button { choose(model) } label: {
            HStack(spacing: 6) {
                if showRoute { ProviderMark(provider: model.makerKey, size: 14) }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(model.label)
                        if let tag = model.tag {
                            Text(tag).font(.system(size: 11)).foregroundStyle(Palette.muted).fixedSize()
                        }
                    }
                    if showRoute {
                        Text(Agent.Model.said(model.provider)).font(.system(size: 11.5)).foregroundStyle(Palette.muted)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if model == current {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
                }
            }
            .padding(.horizontal, 7)
            .frame(height: showRoute ? 46 : 32)
            .background(highlighted ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(model == current ? .isSelected : [])
        .help([model.name, model.billingLabel, model.window].compactMap { $0 }.joined(separator: " · "))
    }
}

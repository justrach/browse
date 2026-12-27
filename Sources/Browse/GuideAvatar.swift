import SwiftUI
import ImageIO

/// The bundled Lottie compositions use one embedded PNG layer per frame.
/// Decode once off the main thread. No web view or network access is needed.
private struct GuideAnimation: Sendable {
    struct Composition: Decodable {
        struct Layer: Decodable { let refId: String; let ip: Int }
        struct Asset: Decodable { let id: String; let p: String }
        let fr: Double
        let layers: [Layer]
        let assets: [Asset]
    }

    let frames: [CGImage]
    let interval: Duration

    init?(_ guide: BrowseGuide) {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Resources/Guides/\(guide.rawValue).json")
        let url = Bundle.main.url(forResource: guide.rawValue, withExtension: "json", subdirectory: "Guides")
        guard let data = try? Data(contentsOf: url ?? source),
              let file = try? JSONDecoder().decode(Composition.self, from: data),
              (1...60).contains(file.fr), !file.layers.isEmpty else { return nil }
        let prefix = "data:image/png;base64,"
        var images: [String: CGImage] = [:]
        for asset in file.assets where asset.p.hasPrefix(prefix) {
            guard let bytes = Data(base64Encoded: String(asset.p.dropFirst(prefix.count))),
                  let png = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(png, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            else { return nil }
            images[asset.id] = image
        }
        frames = file.layers.sorted { $0.ip < $1.ip }.compactMap { images[$0.refId] }
        guard frames.count == file.layers.count else { return nil }
        interval = .seconds(1 / file.fr)
    }
}

/// Decode each requested character once, off the main actor.
private actor GuideCache {
    static let shared = GuideCache()
    private var clips: [BrowseGuide: GuideAnimation] = [:]

    func load(_ guide: BrowseGuide) -> GuideAnimation? {
        if let clip = clips[guide] { return clip }
        let clip = GuideAnimation(guide)
        clips[guide] = clip
        return clip
    }
}

struct GuideAvatar: View {
    let guide: BrowseGuide
    let size: CGFloat
    var active = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hovering = false
    @State private var frame = 0
    @State private var clip: GuideAnimation?

    private struct Playback: Equatable {
        let guide: BrowseGuide
        let active, hovering, reduced: Bool
    }

    var body: some View {
        let play = Playback(guide: guide, active: active, hovering: hovering, reduced: reduced)
        Group {
            if let clip {
                Image(decorative: clip.frames[frame], scale: 2)
                    .resizable().interpolation(.high).scaledToFit()
            } else {
                Color.clear
            }
        }
        .frame(width: size, height: size)
        .onHover { hovering = $0 }
        .accessibilityHidden(true)
        .task(id: play) {
            let animation = await GuideCache.shared.load(play.guide)
            guard !Task.isCancelled, let animation else { return }
            frame = 0
            clip = animation
            guard !play.reduced, play.active || play.hovering || size >= 44 else { return }
            do {
                repeat {
                    for index in animation.frames.indices {
                        frame = index
                        try await Task.sleep(for: animation.interval)
                    }
                    frame = 0
                    if play.active { try await Task.sleep(for: .seconds(1.2)) }
                } while play.active && !Task.isCancelled
            } catch { return }
        }
    }
}

/// The identity belongs to the same line as the actual progress, including
/// when an answer switches from a live step to a collapsed summary.
struct GuideLabel: View {
    let guide: BrowseGuide
    let full: Bool
    var active = false

    var body: some View {
        HStack(spacing: 5) {
            GuideAvatar(guide: guide, size: full ? 29 : 23, active: active)
            Text(guide.name)
                .font(.system(size: full ? 14 : 12.5, weight: .medium))
                .foregroundStyle(Palette.ink)
        }
        .fixedSize()
        .help(guide.detail + " with graff")
        .accessibilityElement(children: .combine)
        .accessibilityHint(guide.detail)
        .transition(Motion.reduced ? .opacity : .scale(scale: 0.94, anchor: .leading).combined(with: .opacity))
    }
}

/// Observe the saved chat here, so a new turn only changes the tab's icon
/// and doesn't make the tab strip observe every streamed word.
struct ChatMark: View {
    @ObservedObject var chats: Chats
    let id: UUID
    let size: CGFloat

    var body: some View {
        Group {
            if let guide = chats.all.first(where: { $0.id == id })?.guide {
                GuideAvatar(guide: guide, size: size + 5)
                    .id(guide)
                    .help(guide.name)
            } else {
                Image(systemName: "bubble.left")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink.opacity(0.68))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

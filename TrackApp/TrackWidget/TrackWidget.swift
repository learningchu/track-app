import AppIntents
import WidgetKit
import SwiftUI
import ActivityKit

struct Entry: TimelineEntry {
    var date: Date
    var np: NowPlaying
    var cover: UIImage?
}

struct TrackConfigIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Track 配置"
    @Parameter(title: "HA 地址") var haURL: String?
    @Parameter(title: "令牌") var haToken: String?
}

struct Provider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: .now, np: NowPlaying(), cover: nil) }
    func snapshot(for configuration: TrackConfigIntent, in context: Context) async -> Entry {
        await makeEntry(configuration)
    }
    func timeline(for configuration: TrackConfigIntent, in context: Context) async -> Timeline<Entry> {
        let entry = await makeEntry(configuration)
        let next = min(entry.np.endDate.addingTimeInterval(2), Date().addingTimeInterval(60))
        return Timeline(entries: [entry], policy: .after(max(next, Date().addingTimeInterval(15))))
    }
    func makeEntry(_ configuration: TrackConfigIntent) async -> Entry {
        if let u = configuration.haURL, !u.isEmpty { Config.haURL = u }
        if let t = configuration.haToken, !t.isEmpty { Config.token = t }
        return await fetchEntry()
    }
    func fetchEntry() async -> Entry {
        var np = await HAClient.fetch() ?? NowPlaying()
        if np.title == "小爱 Pro" && !HAClient.lastError.isEmpty {
            np.artist = HAClient.lastError
        }
        await HAClient.downloadCover(np)
        let cover = CoverStore.loadData().flatMap(UIImage.init(data:))
        return Entry(date: .now, np: np, cover: cover)
    }
}

struct CoverView: View {
    var cover: UIImage?
    var size: CGFloat
    var body: some View {
        if let cover {
            Image(uiImage: cover).resizable().scaledToFill()
                .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size * 0.18))
        } else {
            RoundedRectangle(cornerRadius: size * 0.18).fill(.quaternary)
                .frame(width: size, height: size)
                .overlay(Image(systemName: "music.note").foregroundStyle(.secondary))
        }
    }
}

struct TrackWidgetView: View {
    @Environment(\.widgetFamily) var family
    var entry: Entry
    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                Image(systemName: entry.np.isPlaying ? "pause.fill" : "music.note").font(.title3)
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.np.title).font(.headline).lineLimit(1)
                    Text(entry.np.artist).font(.caption).lineLimit(1)
                }
            case .systemSmall:
                VStack(alignment: .leading, spacing: 8) {
                    CoverView(cover: entry.cover, size: 64)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.np.title).font(.subheadline.bold()).foregroundStyle(.white).lineLimit(1)
                        Text(entry.np.artist).font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                    }
                    HStack(spacing: 18) {
                        iconButton(entry.np.isPlaying ? "pause.fill" : "play.fill", intent: ToggleIntent(), size: 22)
                        iconButton("forward.fill", intent: NextIntent(), size: 18)
                    }
                }
            default:
                VStack(spacing: 12) {
                    HStack(spacing: 14) {
                        CoverView(cover: entry.cover, size: 76)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.np.title).font(.headline).foregroundStyle(.white).lineLimit(1)
                            Text(entry.np.artist).font(.subheadline).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                            Text(entry.np.album).font(.caption).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "arrow.clockwise").foregroundStyle(.white.opacity(0.7))
                    }
                    HStack(spacing: 10) {
                        pillButton("－", intent: VolDownIntent())
                        pillButton("＋", intent: VolUpIntent())
                        pillIcon(entry.np.isPlaying ? "pause.fill" : "play.fill", intent: ToggleIntent())
                        pillIcon("forward.fill", intent: NextIntent())
                    }
                }
            }
        }
        .containerBackground(for: .widget) {
            ZStack {
                if let cover = entry.cover {
                    Image(uiImage: cover).resizable().scaledToFill().blur(radius: 45)
                } else {
                    Color(red: 0.16, green: 0.3, blue: 0.42)
                }
                Color.black.opacity(0.15)
                LinearGradient(colors: [.white.opacity(0.38), .white.opacity(0.05)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
    }

    func pillButton<I: AppIntent>(_ label: String, intent: I, wide: Bool = false) -> some View {
        Button(intent: intent) {
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color(red: 0.25, green: 0.55, blue: 1))
                .frame(width: wide ? 76 : 48, height: 38)
                .background(.white.opacity(0.28), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    func pillIcon<I: AppIntent>(_ symbol: String, intent: I) -> some View {
        Button(intent: intent) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color(red: 0.25, green: 0.55, blue: 1))
                .frame(width: 76, height: 38)
                .background(.white.opacity(0.28), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    func iconButton<I: AppIntent>(_ symbol: String, intent: I, size: CGFloat) -> some View {
        Button(intent: intent) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct TrackWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "TrackWidget", intent: TrackConfigIntent.self, provider: Provider()) { entry in
            TrackWidgetView(entry: entry)
        }
        .configurationDisplayName("Track")
        .description("小爱 Pro 正在播放")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

// MARK: - Live Activity

struct ActivityCover: View {
    var size: CGFloat
    var data: Data?
    var body: some View {
        CoverView(cover: (data ?? CoverStore.loadData()).flatMap(UIImage.init(data:)), size: size)
    }
}

struct TrackLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TrackAttributes.self) { context in
            // Lock screen
            HStack(spacing: 12) {
                ActivityCover(size: 52, data: context.state.cover)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.state.title).font(.headline).lineLimit(1)
                    Text(context.state.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    if context.state.isPlaying {
                        ProgressView(timerInterval: context.state.start...context.state.end, countsDown: false)
                            .tint(.white)
                    }
                }
                Spacer()
                Button(intent: ToggleIntent()) {
                    Image(systemName: context.state.isPlaying ? "pause.fill" : "play.fill").font(.title2)
                }.buttonStyle(.plain)
                Button(intent: NextIntent()) { Image(systemName: "forward.fill") }
                    .buttonStyle(.plain)
            }
            .padding()
            .activityBackgroundTint(Color.black.opacity(0.55))
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { ActivityCover(size: 64, data: context.state.cover) }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(context.state.title).font(.headline).foregroundStyle(.white).lineLimit(1)
                        Text(context.state.artist).font(.subheadline).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
                        .foregroundStyle(.white.opacity(0.7))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 12) {
                        HStack(spacing: 10) {
                            Text(timerInterval: context.state.start...context.state.end, countsDown: false)
                                .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.6)).frame(width: 42, alignment: .leading)
                            ProgressView(timerInterval: context.state.start...context.state.end, countsDown: false)
                                .progressViewStyle(.linear)
                                .labelsHidden()
                                .tint(.white.opacity(0.85))
                                .frame(maxWidth: .infinity)
                                .layoutPriority(1)
                            HStack(spacing: 0) {
                                Text("-").font(.caption).foregroundStyle(.white.opacity(0.6))
                                Text(timerInterval: context.state.start...context.state.end, countsDown: true)
                                    .font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.6)).frame(width: 42, alignment: .leading)
                            }
                        }
                        HStack {
                            Button(intent: FavIntent()) { Image(systemName: "star") }
                                .foregroundStyle(.white.opacity(0.75))
                            Spacer()
                            Button(intent: PrevIntent()) { Image(systemName: "backward.fill") }
                            Spacer()
                            Button(intent: ToggleIntent()) {
                                Image(systemName: context.state.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 40))
                            }
                            Spacer()
                            Button(intent: NextIntent()) { Image(systemName: "forward.fill") }
                            Spacer()
                            Button(intent: VolUpIntent()) { Image(systemName: "airplayaudio") }
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        .font(.system(size: 26))
                        .foregroundStyle(.white)
                        .buttonStyle(.plain)
                        .padding(.horizontal, 8)
                    }
                }
            } compactLeading: {
                ActivityCover(size: 24, data: context.state.cover)
            } compactTrailing: {
                Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
            } minimal: {
                Image(systemName: "music.note")
            }
        }
    }
}

@main
struct TrackWidgetBundle: WidgetBundle {
    var body: some Widget {
        TrackWidget()
        TrackLiveActivity()
    }
}

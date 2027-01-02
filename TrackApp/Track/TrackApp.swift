import SwiftUI
import AVFoundation
import ActivityKit
import WidgetKit
import Security
import MediaPlayer

@main
struct TrackApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

enum Keychain {
    static func save(_ value: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrAccount as String: "haToken"]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        SecItemAdd(add as CFDictionary, nil)
    }
}

final class KeepAlive {
    static let shared = KeepAlive()
    private var player: AVAudioPlayer?
    private var timer: Timer?
    func start() {
        guard player == nil else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        // 1s of silence, looped: keeps the app alive in background so the
        // Live Activity can follow natural track changes (no APNs on a
        // free certificate).
        let sampleRate = 8000
        var wav = Data()
        let dataSize = sampleRate * 2
        func append32(_ v: UInt32) { var x = v.littleEndian; wav.append(Data(bytes: &x, count: 4)) }
        func append16(_ v: UInt16) { var x = v.littleEndian; wav.append(Data(bytes: &x, count: 2)) }
        wav.append("RIFF".data(using: .ascii)!); append32(UInt32(36 + dataSize))
        wav.append("WAVEfmt ".data(using: .ascii)!); append32(16); append16(1); append16(1)
        append32(UInt32(sampleRate)); append32(UInt32(sampleRate * 2)); append16(2); append16(16)
        wav.append("data".data(using: .ascii)!); append32(UInt32(dataSize))
        wav.append(Data(count: dataSize))
        player = try? AVAudioPlayer(data: wav)
        player?.numberOfLoops = -1
        player?.volume = 0.01
        player?.play()
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { _ in
            Task { await HAClient.call("media_player", "media_play", entity: Config.entity); await refreshLiveActivities() }
            return .success
        }
        center.pauseCommand.addTarget { _ in
            Task { await HAClient.call("media_player", "media_pause", entity: Config.entity); await refreshLiveActivities() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { _ in
            Task { await HAClient.call("media_player", "media_play_pause", entity: Config.entity); await refreshLiveActivities() }
            return .success
        }
        center.nextTrackCommand.addTarget { _ in
            Task { await HAClient.call("media_player", "media_next_track", entity: Config.entity); await refreshLiveActivities() }
            return .success
        }
        center.previousTrackCommand.addTarget { _ in
            Task { await HAClient.call("media_player", "media_previous_track", entity: Config.entity); await refreshLiveActivities() }
            return .success
        }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            if self?.player?.isPlaying != true {
                try? AVAudioSession.sharedInstance().setActive(true)
                self?.player?.play()
            }
            Task { await refreshLiveActivities() }
        }
    }
}

struct ContentView: View {
    @State private var np = NowPlaying()
    @State private var cover: UIImage?
    @State private var showSettings = false
    @State private var status = ""
    @State private var lyrics: [(Double, String)] = []
    @State private var bg: Color = Color(red: 0.16, green: 0.1, blue: 0.08)
    @State private var showLyrics = true
    @State private var lyricsPage = false
    @State private var showPlaylist = false
    @State private var queue: [(String, String)] = []
    @State private var queueMsg = ""
    @State private var volume: Double = 0.5
    @State private var draggingVolume = false

    var body: some View {
        ZStack {
            ZStack {
                if let cover {
                    GeometryReader { geo in
                        Image(uiImage: cover).resizable().scaledToFill()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .blur(radius: 70).clipped()
                    }
                        .animation(.easeInOut(duration: 1.2), value: cover)
                } else {
                    bg
                }
                LinearGradient(colors: [.black.opacity(0.18), .black.opacity(0.45)],
                               startPoint: .top, endPoint: .bottom)
            }
            .ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    if !status.isEmpty {
                        Text(status).font(.caption).foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(.black.opacity(0.45), in: Capsule())
                    }
                    Spacer()
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape").foregroundStyle(.white.opacity(0.7))
                    }
                }
                Spacer()
                Color.clear
                .frame(width: 330, height: 330)
                .overlay {
                    if let cover {
                        Image(uiImage: cover).resizable().scaledToFill()
                    } else {
                        Rectangle().fill(.white.opacity(0.15))
                            .overlay(Image(systemName: "music.note")
                                .font(.system(size: 72)).foregroundStyle(.white.opacity(0.6)))
                    }
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .scaleEffect(np.isPlaying ? 1.0 : 0.9)
                .shadow(color: .black.opacity(0.55), radius: np.isPlaying ? 34 : 16, y: 18)
                .animation(.spring(response: 0.65, dampingFraction: 0.72), value: np.isPlaying)
                .animation(.easeInOut(duration: 0.5), value: cover)
                Spacer()
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(np.title).font(.title3.bold()).foregroundStyle(.white)
                            .lineLimit(1).truncationMode(.tail)
                        Text(np.artist).font(.title3).foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1).truncationMode(.tail)
                    }
                    Spacer()
                    Button {
                        Task { await HAClient.call("switch", "toggle", entity: "switch.gedan"); await refresh(delay: 1.2) }
                    } label: {
                        Image(systemName: "star").font(.title3).foregroundStyle(.white.opacity(0.85))
                    }
                    Button { withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { showPlaylist = true } } label: {
                        Image(systemName: "ellipsis").font(.title3).foregroundStyle(.white.opacity(0.85))
                    }.padding(.leading, 18)
                }
                if np.duration > 0 {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        VStack(spacing: 6) {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(.white.opacity(0.28))
                                    Capsule().fill(.white.opacity(0.85))
                                        .frame(width: geo.size.width * min(1, np.realPosition / max(1, np.duration)))
                                }
                            }.frame(height: 6)
                            HStack {
                                Text(fmt(np.realPosition)); Spacer()
                                Text("-" + fmt(max(0, np.duration - np.realPosition)))
                            }.font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.55))
                        }
                    }.padding(.top, 18)
                }
                HStack(spacing: 56) {
                    Button {
                        Task { await HAClient.call("media_player", "media_previous_track"); await refresh(delay: 1.2) }
                    } label: { Image(systemName: "backward.fill").font(.system(size: 36)) }
                    Button {
                        Task { await HAClient.call("media_player", "media_play_pause"); await refresh(delay: 0.8) }
                    } label: {
                        Image(systemName: np.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 52))
                            .contentTransition(.symbolEffect(.replace))
                    }
                    Button {
                        Task { await HAClient.call("media_player", "media_next_track"); await refresh(delay: 1.2) }
                    } label: { Image(systemName: "forward.fill").font(.system(size: 36)) }
                }
                .foregroundStyle(.white)
                .padding(.top, 26)
                HStack(spacing: 12) {
                    Image(systemName: "speaker.fill").foregroundStyle(.white.opacity(0.55))
                    Slider(value: $volume, in: 0...1) { editing in
                        draggingVolume = editing
                        if !editing { Task { await HAClient.setVolume(volume) } }
                    }.tint(.white.opacity(0.85))
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.white.opacity(0.55))
                }.padding(.top, 30)
                HStack {
                    Button {
                        lyricsPage = true
                    } label: {
                        Image(systemName: "quote.bubble").foregroundStyle(.white)
                    }
                    Spacer()
                    Button {
                        Task { await HAClient.call("switch", "turn_on", entity: "switch.pro_vol_up") }
                    } label: {
                        Image(systemName: "airplayaudio").foregroundStyle(.white.opacity(0.85))
                    }
                    Spacer()
                    Button { withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { showPlaylist = true } } label: {
                        Image(systemName: "list.bullet").foregroundStyle(.white.opacity(0.55))
                    }
                }
                .font(.title3)
                .padding(.top, 22)
            }
            .padding(.horizontal, 28).padding(.vertical, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .fullScreenCover(isPresented: $lyricsPage) { lyricsFullPage }
        .fullScreenCover(isPresented: $showPlaylist) {
            ZStack {
                if let cover {
                    GeometryReader { geo in
                        Image(uiImage: cover).resizable().scaledToFill()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .blur(radius: 80).clipped()
                    }.ignoresSafeArea()
                }
                Color.black.opacity(0.35).ignoresSafeArea()
                VStack(alignment: .leading, spacing: 16) {
                    Capsule().fill(.white.opacity(0.5)).frame(width: 40, height: 5)
                        .frame(maxWidth: .infinity)
                    HStack(spacing: 14) {
                        if let cover {
                            Color.clear.frame(width: 64, height: 64)
                                .overlay(Image(uiImage: cover).resizable().scaledToFill())
                                .clipped().clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(np.title).font(.title3.bold()).foregroundStyle(.white).lineLimit(1)
                            Text(np.artist).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                        }
                        Spacer()
                        Button { Task { await HAClient.call("switch", "toggle", entity: "switch.gedan") } } label: {
                            Image(systemName: "star").font(.system(size: 22)).foregroundStyle(.white)
                        }
                        Button { withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { showPlaylist = false } } label: {
                            Image(systemName: "ellipsis").font(.system(size: 22)).foregroundStyle(.white)
                        }
                    }
                    Text("继续播放").font(.title3.bold()).foregroundStyle(.white)
                    if queue.isEmpty {
                        Text(queueMsg.isEmpty ? "正在拿队列…" : queueMsg)
                            .font(.footnote).foregroundStyle(.white.opacity(0.7))
                        Spacer()
                    } else {
                        ScrollView(showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 18) {
                                ForEach(Array(queue.enumerated()), id: \.offset) { idx, song in
                                    HStack(spacing: 14) {
                                        AsyncImage(url: coverURL(song.0, song.1)) { img in
                                            img.resizable().scaledToFill()
                                        } placeholder: {
                                            RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.15))
                                                .overlay(Image(systemName: "music.note").foregroundStyle(.white.opacity(0.6)))
                                        }
                                        .frame(width: 52, height: 52).clipped()
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(song.0).foregroundStyle(.white).lineLimit(1)
                                            Text(song.1).font(.subheadline).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: "line.3.horizontal").foregroundStyle(.white.opacity(0.4))
                                    }
                                    .contentShape(Rectangle())
                                    .onTapGesture { Task { await playQueued(idx) } }
                                }
                            }
                        }
                    }
                    Button {
                        showPlaylist = false
                        Task { await HAClient.call("switch", "toggle", entity: "switch.gedan"); await refresh(delay: 1.2) }
                    } label: {
                        Label("播放收藏歌单", systemImage: "heart.fill")
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                    }.buttonStyle(.borderedProminent)
                }
                .padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 20)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task { await loadQueue() }
        }
        .sheet(isPresented: $showSettings) { SettingsView { Task { await refresh() } } }
        .task {
            Config.migrate()
            KeepAlive.shared.start()
            if !Config.configured { showSettings = true }
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(nanoseconds: 4_000_000_000)
            }
        }
    }

    var lyricsFullPage: some View {
        ZStack {
            if let cover {
                GeometryReader { geo in
                    Image(uiImage: cover).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .blur(radius: 80).clipped()
                }.ignoresSafeArea()
            } else {
                LinearGradient(colors: [bg, .black], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            }
            Color.black.opacity(0.22).ignoresSafeArea()
            VStack(spacing: 0) {
                Capsule().fill(.white.opacity(0.5)).frame(width: 44, height: 5)
                    .padding(.top, 8)
                HStack(spacing: 14) {
                    if let cover {
                        Color.clear.frame(width: 64, height: 64)
                            .overlay(Image(uiImage: cover).resizable().scaledToFill())
                            .clipped().clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(np.title).font(.title3.bold()).foregroundStyle(.white).lineLimit(1)
                        Text(np.artist).font(.body).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                    }
                    Spacer()
                    Button {
                        Task { await HAClient.call("switch", "toggle", entity: "switch.gedan") }
                    } label: {
                        Image(systemName: "star.fill").font(.title2).foregroundStyle(.white)
                    }
                    Button { lyricsPage = false } label: {
                        Image(systemName: "ellipsis").font(.title2).foregroundStyle(.white)
                    }.padding(.leading, 16)
                }
                .padding(.horizontal, 26).padding(.top, 20).padding(.bottom, 6)
                if lyrics.isEmpty {
                    Spacer()
                    Text("暂无歌词").foregroundStyle(.white.opacity(0.6))
                    Spacer()
                } else {
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        let pos = np.realPosition + Config.lyricsOffset
                        let idx = lyrics.lastIndex(where: { $0.0 <= pos }) ?? -1
                        ScrollViewReader { proxy in
                            ScrollView(showsIndicators: false) {
                                VStack(alignment: .leading, spacing: 30) {
                                    ForEach(Array(lyrics.enumerated()), id: \.offset) { i, line in
                                        if i == idx {
                                            let next = i + 1 < lyrics.count ? lyrics[i + 1].0 : line.0 + 4
                                            let raw = min(1, max(0, (pos - line.0) / max(0.1, next - line.0)))
                                            let frac = 1 - pow(1 - raw, 1.35)
                                            ZStack(alignment: .leading) {
                                                Text(line.1)
                                                    .font(.system(size: 34, weight: .bold))
                                                    .foregroundStyle(.white.opacity(0.45))
                                                Text(line.1)
                                                    .font(.system(size: 34, weight: .bold))
                                                    .foregroundStyle(.white)
                                                    .mask(alignment: .leading) {
                                                        GeometryReader { geo in
                                                            Rectangle().frame(width: geo.size.width * frac)
                                                        }
                                                    }
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                                .id(i)
                                        } else {
                                            Text(line.1)
                                                .font(.system(size: 30, weight: .semibold))
                                                .foregroundStyle(.white.opacity(max(0.25, 0.62 - Double(abs(i - idx)) * 0.07)))
                                                .blur(radius: min(7, 1.8 + Double(abs(i - idx)) * 1.1))
                                                .id(i)
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 26)
                                .padding(.vertical, 110)
                            }
                            .onChange(of: idx) { _, new in
                                withAnimation(.easeInOut(duration: 0.6)) {
                                    proxy.scrollTo(new, anchor: .center)
                                }
                            }
                            .onAppear { proxy.scrollTo(max(0, idx), anchor: .center) }
                        }
                    }
                }
                if np.duration > 0 {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        VStack(spacing: 6) {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(.white.opacity(0.3))
                                    Capsule().fill(.white.opacity(0.9))
                                        .frame(width: geo.size.width * min(1, np.realPosition / max(1, np.duration)))
                                }
                            }.frame(height: 6)
                            HStack {
                                Text(fmt(np.realPosition)); Spacer()
                                Text("-" + fmt(max(0, np.duration - np.realPosition)))
                            }.font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.6))
                        }
                    }
                    .padding(.horizontal, 26).padding(.top, 10)
                }
                HStack(spacing: 64) {
                    Button {
                        Task { await HAClient.call("media_player", "media_previous_track"); await refresh(delay: 1.2) }
                    } label: { Image(systemName: "backward.fill").font(.system(size: 34)) }
                    Button {
                        Task { await HAClient.call("media_player", "media_play_pause"); await refresh(delay: 0.8) }
                    } label: {
                        Image(systemName: np.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 50))
                            .contentTransition(.symbolEffect(.replace))
                    }
                    Button {
                        Task { await HAClient.call("media_player", "media_next_track"); await refresh(delay: 1.2) }
                    } label: { Image(systemName: "forward.fill").font(.system(size: 34)) }
                }
                .foregroundStyle(.white)
                .padding(.top, 24)
                HStack(spacing: 12) {
                    Image(systemName: "speaker.fill").foregroundStyle(.white.opacity(0.55))
                    Slider(value: $volume, in: 0...1) { editing in
                        draggingVolume = editing
                        if !editing { Task { await HAClient.setVolume(volume) } }
                    }.tint(.white.opacity(0.85))
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.white.opacity(0.55))
                }
                .padding(.horizontal, 26).padding(.top, 26)
                HStack(spacing: 90) {
                    Button { lyricsPage = false } label: {
                        Image(systemName: "quote.bubble.fill").font(.title2)
                            .frame(width: 54, height: 54)
                            .background(.white.opacity(0.85), in: Circle())
                            .foregroundStyle(.black.opacity(0.55))
                    }
                    Button {
                        Task { await HAClient.call("switch", "turn_on", entity: "switch.pro_vol_up") }
                    } label: { Image(systemName: "airplayaudio").font(.title2) }
                    Button { lyricsPage = false; showPlaylist = true } label: {
                        Image(systemName: "list.bullet").font(.title2)
                    }
                }
                .foregroundStyle(.white.opacity(0.85))
                .padding(.top, 16).padding(.bottom, 18)
            }
        }
    }

    var lyricsView: some View {
        TimelineView(.periodic(from: .now, by: 0.4)) { _ in
            let pos = np.realPosition + Config.lyricsOffset
            let idx = lyrics.lastIndex(where: { $0.0 <= pos }) ?? -1
            VStack(spacing: 4) {
                ForEach(-1...1, id: \.self) { off in
                    let i = idx + off
                    Text(i >= 0 && i < lyrics.count ? lyrics[i].1 : " ")
                        .font(off == 0 ? .title3.bold() : .body)
                        .foregroundStyle(.white.opacity(off == 0 ? 1 : 0.4))
                        .lineLimit(1).minimumScaleFactor(0.65)
                        .animation(.easeInOut(duration: 0.35), value: idx)
                }
            }.frame(height: 84)
        }
    }

    func coverURL(_ title: String, _ artist: String) -> URL? {
        var base = Config.tfURL
        if base.isEmpty, let u = URL(string: Config.haURL), let host = u.host { base = "http://\(host):18561" }
        if base.hasSuffix("/") { base = String(base.dropLast()) }
        var comps = URLComponents(string: base + "/api/cover/find")
        comps?.queryItems = [URLQueryItem(name: "title", value: title), URLQueryItem(name: "artist", value: artist)]
        return comps?.url
    }

    func playQueued(_ index: Int) async {
        var base = Config.tfURL
        if base.isEmpty, let u = URL(string: Config.haURL), let host = u.host { base = "http://\(host):18561" }
        if base.hasSuffix("/") { base = String(base.dropLast()) }
        let session = URLSession(configuration: .default)
        guard let devURL = URL(string: base + "/api/devices"),
              let (d1, _) = try? await session.data(from: devURL),
              let raw1 = try? JSONSerialization.jsonObject(with: d1) else { return }
        var devices: [[String: Any]] = []
        if let arr = raw1 as? [[String: Any]] { devices = arr }
        if let obj = raw1 as? [String: Any] { devices = (obj["devices"] as? [[String: Any]]) ?? [] }
        let dev = devices.first(where: { (($0["name"] as? String) ?? "").contains("Pro") }) ?? devices.first
        let id = (dev?["id"] as? String) ?? (dev?["id"] as? NSNumber)?.stringValue ?? ""
        guard !id.isEmpty, let qURL = URL(string: base + "/api/devices/\(id)/queue") else { return }
        var req = URLRequest(url: qURL)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("trackferry", forHTTPHeaderField: "X-Requested-With")
        for body in [["action": "play", "index": index], ["index": index], ["action": "jump", "index": index], ["play": index]] as [[String: Any]] {
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            if let (_, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) { break }
        }
        await refresh(delay: 1.2)
        await loadQueue()
    }

    func loadQueue() async {
        queue = []; queueMsg = ""
        var base = Config.tfURL
        if base.isEmpty, let u = URL(string: Config.haURL), let host = u.host {
            base = "http://\(host):18561"
        }
        if base.hasSuffix("/") { base = String(base.dropLast()) }
        let session = URLSession(configuration: .default)
        if !Config.tfPassword.isEmpty, let loginURL = URL(string: base + "/api/login") {
            var req = URLRequest(url: loginURL)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("trackferry", forHTTPHeaderField: "X-Requested-With")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["password": Config.tfPassword, "remember": true])
            }
        guard let devURL = URL(string: base + "/api/devices"),
              let (d1, r1) = try? await session.data(from: devURL) else {
            queueMsg = "连不上 TrackFerry，检查地址。"; return
        }
        let code1 = (r1 as? HTTPURLResponse)?.statusCode ?? 0
        let raw1 = try? JSONSerialization.jsonObject(with: d1)
        var devices: [[String: Any]] = []
        if let arr = raw1 as? [[String: Any]] { devices = arr }
        if let obj = raw1 as? [String: Any] {
            devices = (obj["devices"] as? [[String: Any]]) ?? (obj["items"] as? [[String: Any]]) ?? (obj["data"] as? [[String: Any]]) ?? []
        }
        if devices.isEmpty {
            queueMsg = "设备列表空 HTTP \(code1)，可能需要填密码。"; return
        }
        let dev = devices.first(where: { (($0["name"] as? String) ?? "").contains("Pro") }) ?? devices.first
        let id = (dev?["id"] as? String) ?? (dev?["id"] as? NSNumber)?.stringValue
            ?? (dev?["device_id"] as? String) ?? (dev?["deviceId"] as? String) ?? ""
        guard !id.isEmpty, let qURL = URL(string: base + "/api/devices/\(id)/queue"),
              let (d2, r2) = try? await session.data(from: qURL) else {
            queueMsg = "设备 id 拿不到：\(dev?.keys.sorted().joined(separator: ",") ?? "")"; return
        }
        let code2 = (r2 as? HTTPURLResponse)?.statusCode ?? 0
        let raw2 = try? JSONSerialization.jsonObject(with: d2)
        var songs: [[String: Any]] = []
        if let arr = raw2 as? [[String: Any]] { songs = arr }
        if let obj = raw2 as? [String: Any] {
            songs = (obj["songs"] as? [[String: Any]]) ?? (obj["items"] as? [[String: Any]]) ?? (obj["queue"] as? [[String: Any]]) ?? (obj["data"] as? [[String: Any]]) ?? []
            if songs.isEmpty {
                queueMsg = "队列空 HTTP \(code2) 字段：\(obj.keys.sorted().joined(separator: ","))"; return
            }
        }
        queue = songs.compactMap { song in
            guard let t = (song["title"] as? String) ?? (song["name"] as? String) else { return nil }
            return (t, (song["artist"] as? String) ?? (song["singer"] as? String) ?? "")
        }
        if queue.isEmpty { queueMsg = "接下来没有排队的歌。" }
    }

    func loadLyrics(title: String, artist: String) async {
        lyrics = []
        let q = "\(title) \(artist)".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        guard let searchURL = URL(string: "https://music.163.com/api/cloudsearch/pc?s=\(q)&type=1&offset=0&limit=5")
        else { return }
        var req = URLRequest(url: searchURL)
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = obj["result"] as? [String: Any],
              let songs = result["songs"] as? [[String: Any]],
              let first = songs.first, let id = first["id"] as? NSNumber,
              let lyricURL = URL(string: "https://music.163.com/api/song/lyric?id=\(id.intValue)&lv=1&kv=1&tv=-1")
        else { return }
        var req2 = URLRequest(url: lyricURL)
        req2.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        guard let (data2, _) = try? await URLSession.shared.data(for: req2),
              let obj2 = try? JSONSerialization.jsonObject(with: data2) as? [String: Any],
              let lrc = obj2["lrc"] as? [String: Any],
              let text = lrc["lyric"] as? String else { return }
        var lines: [(Double, String)] = []
        for raw in text.split(separator: "\n") {
            var rest = String(raw)
            var times: [Double] = []
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let tag = String(rest[rest.index(after: rest.startIndex)..<close])
                let parts = tag.split(separator: ":")
                if parts.count == 2, let m = Double(parts[0]), let sec = Double(parts[1]) {
                    times.append(m * 60 + sec)
                }
                rest = String(rest[rest.index(after: close)...])
            }
            let line = rest.trimmingCharacters(in: .whitespaces)
            let credit = line.contains("作词") || line.contains("作曲") || line.contains("编曲") || line.contains("制作人")
            if !line.isEmpty && !credit { for t in times { lines.append((t, line)) } }
        }
        lyrics = lines.sorted { $0.0 < $1.0 }
        if lyrics.isEmpty { await loadLyricsLRCLIB(title: title, artist: artist) }
    }

    func loadLyricsLRCLIB(title: String, artist: String) async {
        var comps = URLComponents(string: "https://lrclib.net/api/get")!
        comps.queryItems = [URLQueryItem(name: "track_name", value: title),
                            URLQueryItem(name: "artist_name", value: artist)]
        guard let url = comps.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = obj["syncedLyrics"] as? String else { return }
        var lines: [(Double, String)] = []
        for raw in text.split(separator: "\n") {
            var rest = String(raw)
            var times: [Double] = []
            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let tag = String(rest[rest.index(after: rest.startIndex)..<close])
                let parts = tag.split(separator: ":")
                if parts.count == 2, let m = Double(parts[0]), let sec = Double(parts[1]) {
                    times.append(m * 60 + sec)
                }
                rest = String(rest[rest.index(after: close)...])
            }
            let line = rest.trimmingCharacters(in: .whitespaces)
            let credit = line.contains("作词") || line.contains("作曲") || line.contains("编曲") || line.contains("制作人")
            if !line.isEmpty && !credit { for t in times { lines.append((t, line)) } }
        }
        lyrics = lines.sorted { $0.0 < $1.0 }
    }

    func fmt(_ s: Double) -> String {
        let t = max(0, Int(s))
        return "\(t / 60):\(String(format: "%02d", t % 60))"
    }

    func refresh(delay: Double = 0) async {
        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        guard var fresh = await HAClient.fetch() else {
            if Config.configured { status = "连不上 HA，检查地址/令牌/网络" }
            return
        }
        status = ""
        let changed = fresh.title != np.title
        np = fresh
        if !draggingVolume { volume = fresh.volume }
        if changed { Task {
            await loadLyrics(title: fresh.title, artist: fresh.artist)
            if lyrics.isEmpty { await loadLyricsLRCLIB(title: fresh.title, artist: fresh.artist) }
        } }
        if changed || cover == nil {
            if changed { cover = nil }
            var got: UIImage?
            for attempt in 0..<4 {
                if attempt > 0 { try? await Task.sleep(nanoseconds: 1_500_000_000) }
                if let data = await HAClient.downloadCover(fresh), let img = UIImage(data: data) {
                    got = img; break
                }
            }
            if let got {
                cover = got
                fresh.coverData = got.jpegData(compressionQuality: 0.6).flatMap(CoverStore.thumbnail)
                np.coverData = fresh.coverData
                if let c = got.averageColor { bg = c }
            } else if !changed, let data = CoverStore.loadData(), let img = UIImage(data: data) {
                cover = img
                if let c = img.averageColor { bg = c }
            }
        }
        if fresh.coverData == nil, let cover {
            fresh.coverData = cover.jpegData(compressionQuality: 0.5).flatMap(CoverStore.thumbnail)
        }
        for activity in Activity<TrackAttributes>.activities where activity.activityState == .active {
            await activity.update(ActivityContent(state: fresh.contentState,
                                                  staleDate: fresh.endDate.addingTimeInterval(120)))
        }
        WidgetCenter.shared.reloadAllTimelines()
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: fresh.title,
            MPMediaItemPropertyArtist: fresh.artist,
            MPMediaItemPropertyAlbumTitle: fresh.album,
            MPMediaItemPropertyPlaybackDuration: fresh.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: fresh.realPosition,
            MPNowPlayingInfoPropertyPlaybackRate: fresh.isPlaying ? 1.0 : 0.0,
        ]
        if let cover {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: cover.size) { _ in cover }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        for a in Activity<TrackAttributes>.activities where a.activityState != .active {
            Task { await a.end(nil, dismissalPolicy: .immediate) }
        }
        if !Activity<TrackAttributes>.activities.contains(where: { $0.activityState == .active }) {
            if !ActivityAuthorizationInfo().areActivitiesEnabled {
                status = "实时活动未开启：设置 → Track → 实时活动"
            } else {
            do {
                _ = try Activity.request(
                    attributes: TrackAttributes(entity: Config.entity),
                    content: ActivityContent(state: fresh.contentState,
                                             staleDate: Date().addingTimeInterval(3600)),
                    pushType: nil)
                status = "灵动岛已开启"
            } catch {
                status = "灵动岛启动失败：\(error.localizedDescription)"
            }
            }
        }
    }

    func startLiveActivity() async {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            status = "实时活动未开启：设置 → Track → 实时活动"
            return
        }
        await refresh()
        if !Activity<TrackAttributes>.activities.contains(where: { $0.activityState == .active }) {
            do {
                _ = try Activity.request(
                    attributes: TrackAttributes(entity: Config.entity),
                    content: ActivityContent(state: np.contentState, staleDate: np.endDate.addingTimeInterval(120)))
                status = "灵动岛已开启"
            } catch {
                status = "灵动岛启动失败：\(error.localizedDescription)"
            }
        } else {
            status = "灵动岛已在运行"
        }
    }
}

struct SettingsView: View {
    @Environment(\.dismiss) var dismiss
    @State private var url = Config.haURL
    @State private var token = Config.token
    @State private var entity = Config.entity
    @State private var tfURL = Config.tfURL
    @State private var tfPassword = Config.tfPassword
    @State private var lyricsOffset = Config.lyricsOffset
    var onSave: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Home Assistant") {
                    TextField("地址，如 http://192.168.x.x:8123", text: $url)
                        .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
                    SecureField("长期访问令牌", text: $token)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                }
                Section("TrackFerry（播放列表）") {
                    TextField("地址，留空自动用 HA 主机 18561", text: $tfURL)
                        .keyboardType(.URL).autocorrectionDisabled().textInputAutocapitalization(.never)
                    SecureField("登录密码，没设就留空", text: $tfPassword)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                }
                Section("歌词") {
                    Stepper(value: $lyricsOffset, in: -3...3, step: 0.1) {
                        Text("歌词提前 \(lyricsOffset, specifier: "%.1f") 秒")
                    }
                }
                Section("播放器实体") {
                    TextField("entity_id", text: $entity)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                }
                Section {
                    Text("令牌只存在本机与 App Group（供小组件读取），不上传任何服务器。\n共享组：\(Config.groupID)")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("设置")
            .toolbar {
                Button("保存") {
                    Config.haURL = url
                    Config.token = token
                    Config.entity = entity
                    Config.tfURL = tfURL
                    Config.lyricsOffset = lyricsOffset
                    Config.tfPassword = tfPassword
                    Keychain.save(token)
                    onSave()
                    dismiss()
                }
            }
        }
    }
}

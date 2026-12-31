import Foundation
import SwiftUI
import ActivityKit
import AppIntents
import WidgetKit
#if canImport(UIKit)
import UIKit
#endif

enum Config {
    static var groupID: String {
        if let groups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String],
           let first = groups.first { return first }
        return "group.com.martin.track"
    }
    // sibootx may remap the App Group differently for app and extension;
    // read/write every candidate suite so both sides meet somewhere.
    static var suites: [UserDefaults] {
        var ids: [String] = []
        if let groups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] {
            ids += groups
        }
        ids.append("group.com.martin.track")
        var seen = Set<String>()
        var result: [UserDefaults] = []
        for id in ids where !seen.contains(id) {
            seen.insert(id)
            if let d = UserDefaults(suiteName: id) { result.append(d) }
        }
        result.append(.standard)
        return result
    }
    static func read(_ key: String) -> String? {
        for d in suites {
            if let v = d.string(forKey: key), !v.isEmpty { return v }
        }
        if key == "haURL" || key == "haToken" {
            for activity in Activity<TrackAttributes>.activities {
                let v = key == "haURL" ? activity.content.state.haURL : activity.content.state.haToken
                if !v.isEmpty { return v }
            }
        }
        return nil
    }
    static func write(_ key: String, _ value: String) {
        for d in suites { d.set(value, forKey: key) }
    }
    static var haURL: String {
        get { read("haURL") ?? "" }
        set { write("haURL", newValue.trimmingCharacters(in: .whitespaces)) }
    }
    static var token: String {
        get { read("haToken") ?? "" }
        set { write("haToken", newValue.trimmingCharacters(in: .whitespaces)) }
    }
    static var entity: String {
        get { read("entity") ?? "media_player.ke_ting_xiaomi_zhi_neng_yin_xiang_pro_music" }
        set { write("entity", newValue.trimmingCharacters(in: .whitespaces)) }
    }
    static var tfURL: String {
        get { read("tfURL") ?? "" }
        set { write("tfURL", newValue.trimmingCharacters(in: .whitespaces)) }
    }
    static var lyricsOffset: Double {
        get { read("lyricsOffset").flatMap(Double.init) ?? 0.6 }
        set { write("lyricsOffset", String(newValue)) }
    }
    static var tfPassword: String {
        get { read("tfPassword") ?? "" }
        set { write("tfPassword", newValue) }
    }
    static var configured: Bool { !haURL.isEmpty && !token.isEmpty }
    static func migrate() {
        if configured {
            write("haURL", haURL); write("haToken", token); write("entity", entity)
        }
    }
}

struct NowPlaying {
    var title = "小爱 Pro"
    var artist = ""
    var album = ""
    var state = ""
    var pictureURL: URL?
    var position: Double = 0
    var duration: Double = 0
    var volume: Double = 0.5
    var coverData: Data?
    var updatedAt = Date()
    var isPlaying: Bool { state == "playing" }
    var realPosition: Double {
        isPlaying ? position + Date().timeIntervalSince(updatedAt) : position
    }
    var startDate: Date { Date().addingTimeInterval(-realPosition) }
    var endDate: Date { duration > 0 ? startDate.addingTimeInterval(duration) : Date().addingTimeInterval(60) }
}

enum HAClient {
    static func request(_ path: String, method: String = "GET", body: [String: Any]? = nil) -> URLRequest? {
        let base = Config.haURL.hasSuffix("/") ? String(Config.haURL.dropLast()) : Config.haURL
        guard let url = URL(string: base + path) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 8
        req.setValue("Bearer \(Config.token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body { req.httpBody = try? JSONSerialization.data(withJSONObject: body) }
        return req
    }

    static var lastError = ""
    static func fetch() async -> NowPlaying? {
        guard Config.configured else {
            lastError = Config.groupID
            return nil
        }
        guard let req = request("/api/states/\(Config.entity)") else {
            lastError = "地址无效 \(Config.haURL)"
            return nil
        }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                lastError = "响应解析失败 HTTP \(code)"
                return nil
            }
            if code != 200 { lastError = "HTTP \(code)"; return nil }
            lastError = ""
        let a = obj["attributes"] as? [String: Any] ?? [:]
        var np = NowPlaying()
        np.state = obj["state"] as? String ?? ""
        np.title = a["media_title"] as? String ?? "小爱 Pro"
        np.artist = a["media_artist"] as? String ?? ""
        np.album = a["media_album_name"] as? String ?? ""
        np.position = (a["media_position"] as? NSNumber)?.doubleValue ?? 0
        np.duration = (a["media_duration"] as? NSNumber)?.doubleValue ?? 0
        np.volume = (a["volume_level"] as? NSNumber)?.doubleValue ?? 0.5
        if let s = a["media_position_updated_at"] as? String {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            np.updatedAt = f.date(from: s) ?? ISO8601DateFormatter().date(from: s) ?? Date()
        }
        if let pic = a["entity_picture"] as? String {
            if pic.hasPrefix("http") { np.pictureURL = URL(string: pic) }
            else {
                let base = Config.haURL.hasSuffix("/") ? String(Config.haURL.dropLast()) : Config.haURL
                np.pictureURL = URL(string: base + pic)
            }
        }
        return np
        } catch {
            lastError = "网络错误 \(error.localizedDescription)"
            return nil
        }
    }

    static func setVolume(_ v: Double) async {
        guard Config.configured,
              let req = request("/api/services/media_player/volume_set", method: "POST",
                                body: ["entity_id": Config.entity, "volume_level": v])
        else { return }
        _ = try? await URLSession.shared.data(for: req)
    }

    static func call(_ domain: String, _ service: String, entity: String? = nil) async {
        guard Config.configured,
              let req = request("/api/services/\(domain)/\(service)", method: "POST",
                                body: ["entity_id": entity ?? Config.entity])
        else { return }
        _ = try? await URLSession.shared.data(for: req)
    }

    @discardableResult
    static func downloadCover(_ np: NowPlaying) async -> Data? {
        guard let url = np.pictureURL else { return nil }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(Config.token)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              UIImage(data: data) != nil else { return nil }
        CoverStore.save(data)
        return data
    }
}

enum CoverStore {
    static var fileURL: URL? {
        if let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Config.groupID) {
            return group.appendingPathComponent("cover.jpg")
        }
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("cover.jpg")
    }
    static func thumbnail(_ data: Data) -> Data? {
        #if canImport(UIKit)
        guard let img = UIImage(data: data) else { return nil }
        let size = CGSize(width: 48, height: 48)
        let renderer = UIGraphicsImageRenderer(size: size)
        let small = renderer.image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
        return small.jpegData(compressionQuality: 0.6)
        #else
        return nil
        #endif
    }
    static func save(_ data: Data) {
        guard let fileURL else { return }
        #if canImport(UIKit)
        if let img = UIImage(data: data) {
            let size = CGSize(width: 300, height: 300)
            let renderer = UIGraphicsImageRenderer(size: size)
            let small = renderer.image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
            if let jpg = small.jpegData(compressionQuality: 0.8) {
                try? jpg.write(to: fileURL)
                return
            }
        }
        #endif
        try? data.write(to: fileURL)
    }
    static func loadData() -> Data? {
        guard let fileURL else { return nil }
        return try? Data(contentsOf: fileURL)
    }
}

// MARK: - Live Activity

struct TrackAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var artist: String
        var isPlaying: Bool
        var start: Date
        var end: Date
        var cover: Data?
        var haURL: String = ""
        var haToken: String = ""
    }
    var entity: String
}

extension NowPlaying {
    var contentState: TrackAttributes.ContentState {
        .init(title: title, artist: artist, isPlaying: isPlaying, start: startDate, end: endDate, cover: coverData, haURL: Config.haURL, haToken: Config.token)
    }
}

private var lastIslandTitle = ""
func refreshLiveActivities() async {
    guard var np = await HAClient.fetch() else { return }
    if np.title == "小爱 Pro" && np.artist.isEmpty { return }
    if let data = await HAClient.downloadCover(np) {
        np.coverData = CoverStore.thumbnail(data)
    }
    let changed = np.title != lastIslandTitle
    lastIslandTitle = np.title
    for activity in Activity<TrackAttributes>.activities where activity.activityState == .active {
        await activity.update(ActivityContent(state: np.contentState, staleDate: np.endDate.addingTimeInterval(120)))
    }
    if changed { WidgetCenter.shared.reloadAllTimelines() }
}

// MARK: - Intents (widget + Live Activity buttons)

// After a control action the player passes through paused/idle while the
// next track loads; poll until it settles so the island does not stick on
// a transitional state.
func settleAndRefresh() async {
    let before = await HAClient.fetch()?.title ?? ""
    for i in 0..<14 {
        try? await Task.sleep(nanoseconds: i == 0 ? 700_000_000 : 900_000_000)
        await refreshLiveActivities()
        WidgetCenter.shared.reloadAllTimelines()
        if let np = await HAClient.fetch(), np.isPlaying, np.title != before { break }
    }
    await refreshLiveActivities()
    WidgetCenter.shared.reloadAllTimelines()
}



struct ToggleIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "播放/暂停"
    func perform() async throws -> some IntentResult {
        await HAClient.call("media_player", "media_play_pause")
        await settleAndRefresh()
        return .result()
    }
}

struct NextIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "下一首"
    func perform() async throws -> some IntentResult {
        await HAClient.call("media_player", "media_next_track")
        await settleAndRefresh()
        return .result()
    }
}

struct PrevIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "上一首"
    func perform() async throws -> some IntentResult {
        await HAClient.call("media_player", "media_previous_track")
        await settleAndRefresh()
        return .result()
    }
}

struct FavIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "收藏歌单"
    func perform() async throws -> some IntentResult {
        await HAClient.call("switch", "toggle", entity: "switch.gedan")
        await settleAndRefresh()
        return .result()
    }
}

struct VolUpIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "音量加"
    func perform() async throws -> some IntentResult {
        await HAClient.call("switch", "toggle", entity: "switch.pro_vol_up")
        return .result()
    }
}

struct VolDownIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "音量减"
    func perform() async throws -> some IntentResult {
        await HAClient.call("switch", "toggle", entity: "switch.pro_vol_down")
        return .result()
    }
}

#if canImport(UIKit)
extension UIImage {
    var averageColor: Color? {
        guard let cg = cgImage else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8,
                            bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Color(red: Double(px[0]) / 255 * 0.72, green: Double(px[1]) / 255 * 0.72,
                     blue: Double(px[2]) / 255 * 0.72)
    }
}
#endif

// The no-permission thumbnail: artwork of the game you played last, read from files Steam
// already keeps on this Mac. Nothing here captures the screen or uses the network.
import AppKit

let steamDataDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Steam")

struct GameArt: Equatable {
    let appID: String
    let hero: URL
    let logo: URL?
}

/// Values of a key in one of Steam's text files, which look like `"key"    "value"`.
func steamValues(_ key: String, in file: URL) -> [String] {
    guard let text = try? String(contentsOf: file, encoding: .utf8),
          let rx = try? NSRegularExpression(pattern: "\"\(key)\"\\s+\"([^\"]*)\"") else { return [] }
    return rx.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
        Range($0.range(at: 1), in: text).map { String(text[$0]) }
    }
}

/// macOS asks before an app may read these places, and this card must never cause a prompt.
func wouldPromptForAccess(_ path: String) -> Bool {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return path.hasPrefix("/Volumes/")
        || ["Desktop", "Documents", "Downloads"].contains { path.hasPrefix("\(home)/\($0)") }
}

/// App IDs of installed games, most recently played first. Reads each game's install record
/// (steamapps/appmanifest_<id>.acf), not your account's config files.
func recentlyPlayed(steam: URL) -> [String] {
    var libraries = [steam]
    libraries += steamValues("path", in: steam.appendingPathComponent("steamapps/libraryfolders.vdf"))
        .filter { !wouldPromptForAccess($0) }
        .map { URL(fileURLWithPath: $0) }
    var played: [String: Int] = [:]
    for library in libraries {
        let apps = library.appendingPathComponent("steamapps")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: apps.path)) ?? []
        for name in names where name.hasPrefix("appmanifest_") && name.hasSuffix(".acf") {
            let id = String(name.dropFirst("appmanifest_".count).dropLast(".acf".count))
            let when = steamValues("LastPlayed", in: apps.appendingPathComponent(name)).first.flatMap { Int($0) }
            if let t = when, t > 0 { played[id] = max(t, played[id] ?? 0) }
        }
    }
    return played.sorted { $0.value > $1.value }.map { $0.key }
}

/// One picture from a game's folder in Steam's library cache. It sits either at the top of the
/// folder or one level down in a hash-named folder; take the newest if there are several.
func cachedArt(_ name: String, appID: String, steam: URL) -> URL? {
    let fm = FileManager.default
    let dir = steam.appendingPathComponent("appcache/librarycache/\(appID)")
    let inner = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
    func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }
    return ([dir] + inner).map { $0.appendingPathComponent(name) }
        .filter { fm.fileExists(atPath: $0.path) }
        .max { modified($0) < modified($1) }
}

/// Art for the most recently played game that has some.
func lastPlayedArt(steam: URL = steamDataDir) -> GameArt? {
    for id in recentlyPlayed(steam: steam) {
        if let hero = cachedArt("library_hero.jpg", appID: id, steam: steam) {
            return GameArt(appID: id, hero: hero, logo: cachedArt("logo.png", appID: id, steam: steam))
        }
    }
    return nil
}

/// The game's wide library art filling the window, with its logo in the middle. Plain layers,
/// so a large picture can never push the window's size around.
final class ArtView: NSView {
    private(set) var art: GameArt?
    private let heroLayer = CALayer()
    private let logoLayer = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        heroLayer.contentsGravity = .resizeAspectFill
        logoLayer.contentsGravity = .resizeAspect
        layer?.addSublayer(heroLayer)
        layer?.addSublayer(logoLayer)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ newArt: GameArt?) {
        art = newArt
        func picture(_ url: URL?) -> CGImage? {
            url.flatMap { NSImage(contentsOf: $0) }?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        heroLayer.contents = picture(newArt?.hero)
        logoLayer.contents = picture(newArt?.logo)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        heroLayer.frame = bounds
        logoLayer.frame = CGRect(x: bounds.width * 0.25, y: bounds.height * 0.3,
                                 width: bounds.width * 0.5, height: bounds.height * 0.4)
        CATransaction.commit()
    }
}

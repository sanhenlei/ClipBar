import Foundation
import Combine
import Sparkle

struct AppVersion: Equatable {
    let shortVersion: String
    let build: String

    var display: String {
        build.isEmpty ? "v\(shortVersion)" : "v\(shortVersion) (\(build))"
    }

    var shortDisplay: String {
        "v\(shortVersion)"
    }

    func isNewer(than other: AppVersion) -> Bool {
        if let lhs = Int(build), let rhs = Int(other.build), lhs != rhs {
            return lhs > rhs
        }
        return shortVersion.compare(other.shortVersion, options: .numeric) == .orderedDescending
    }
}

func parseAppcastVersion(_ xml: String) -> AppVersion? {
    func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        let s = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    func parseBlock(_ block: String) -> AppVersion? {
        let short = firstMatch(#"<sparkle:shortVersionString>([^<]+)</sparkle:shortVersionString>"#, in: block)
            ?? firstMatch(#"sparkle:shortVersionString="([^"]+)""#, in: block)
        let build = firstMatch(#"<sparkle:version>([^<]+)</sparkle:version>"#, in: block)
            ?? firstMatch(#"sparkle:version="([^"]+)""#, in: block)
            ?? ""
        if let short {
            return AppVersion(shortVersion: short, build: build)
        }
        if !build.isEmpty {
            return AppVersion(shortVersion: build, build: build)
        }
        return nil
    }

    if let itemRegex = try? NSRegularExpression(pattern: #"<item\b[^>]*>(.*?)</item>"#, options: [.dotMatchesLineSeparators]) {
        let matches = itemRegex.matches(in: xml, range: NSRange(xml.startIndex..., in: xml))
        if !matches.isEmpty {
            var best: AppVersion?
            for match in matches {
                guard match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: xml) else { continue }
                guard let candidate = parseBlock(String(xml[range])) else { continue }
                if let currentBest = best {
                    if candidate.isNewer(than: currentBest) { best = candidate }
                } else {
                    best = candidate
                }
            }
            return best
        }
    }

    return parseBlock(xml)
}

final class UpdateState: NSObject, ObservableObject, SPUUpdaterDelegate {
    @Published var canCheckForUpdates = true
    @Published var latestVersion: AppVersion?
    @Published var isFetchingLatest = false
    @Published var fetchFailed = false

    let currentVersion: AppVersion
    private let feedURL: URL?
    private var cancellables: Set<AnyCancellable> = []
    private var lastFetchDate: Date?
    var onStatusChange: (() -> Void)?

    override init() {
        let info = Bundle.main.infoDictionary
        let short = (info?["CFBundleShortVersionString"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let build = (info?["CFBundleVersion"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.currentVersion = AppVersion(
            shortVersion: (short?.isEmpty == false) ? short! : "dev",
            build: build ?? ""
        )
        if let raw = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
           let url = URL(string: raw) {
            self.feedURL = url
        } else {
            self.feedURL = nil
        }
        super.init()
    }

    var hasUpdate: Bool {
        latestVersion?.isNewer(than: currentVersion) ?? false
    }

    var currentDisplay: String {
        currentVersion.display
    }

    var latestDisplay: String {
        if let latest = latestVersion { return latest.display }
        if isFetchingLatest { return "检测中…" }
        if fetchFailed { return "获取失败" }
        return "未知"
    }

    var menuItemTitle: String {
        if let latest = latestVersion {
            if hasUpdate {
                return "检查更新（当前 \(currentVersion.shortDisplay) → 最新 \(latest.shortDisplay)）"
            }
            return "检查更新（当前 \(currentVersion.shortDisplay) · 最新 \(latest.shortDisplay)）"
        }
        if isFetchingLatest {
            return "检查更新（当前 \(currentVersion.shortDisplay) · 最新检测中…）"
        }
        return "检查更新（当前 \(currentVersion.shortDisplay)）"
    }

    func attach(updater: SPUUpdater) {
        updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] canCheck in
                self?.canCheckForUpdates = canCheck
            }
            .store(in: &cancellables)
    }

    func refreshLatestVersion(force: Bool = false) {
        guard let url = feedURL else { return }
        if isFetchingLatest { return }
        if !force, let last = lastFetchDate, Date().timeIntervalSince(last) < 60, latestVersion != nil {
            return
        }

        isFetchingLatest = true
        fetchFailed = false
        onStatusChange?()

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("ClipBar/\(currentVersion.shortVersion)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            let statusOK = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? true
            let parsed: AppVersion? = {
                guard error == nil, statusOK, let data, let xml = String(data: data, encoding: .utf8) else { return nil }
                return parseAppcastVersion(xml)
            }()
            DispatchQueue.main.async {
                guard let self else { return }
                self.isFetchingLatest = false
                if let parsed {
                    self.latestVersion = parsed
                    self.fetchFailed = false
                    self.lastFetchDate = Date()
                } else {
                    self.fetchFailed = true
                }
                self.onStatusChange?()
            }
        }.resume()
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let ver = AppVersion(shortVersion: item.displayVersionString, build: item.versionString)
        DispatchQueue.main.async {
            self.latestVersion = ver
            self.fetchFailed = false
            self.lastFetchDate = Date()
            self.onStatusChange?()
        }
    }
}

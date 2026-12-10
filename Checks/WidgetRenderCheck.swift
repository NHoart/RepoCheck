import AppKit
import CryptoKit
import Darwin
import SwiftUI

/// Renders the real widget views offscreen with SwiftUI's ImageRenderer and
/// checks that they contain distinguishable, non-empty content.
///
/// Run via ./check.sh (builds this file together with Sources/Shared and
/// Sources/Widget/WidgetViews.swift).

@main
struct WidgetRenderCheck {
    static func main() async {
        await MainActor.run {
            run()
        }
    }

    @MainActor
    private static func run() {
        let outputDirectory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("build/widget-render", isDirectory: true)
        try? FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let smallSize = CGSize(width: 170, height: 170)
        let mediumSize = CGSize(width: 364, height: 170)
        let largeSize = CGSize(width: 364, height: 382)

        let snapshot = RepoCheckSnapshot.sample
        var altSnapshot = RepoCheckSnapshot.sample
        altSnapshot.pulls = (0..<41).map { index in
            PullRequestInfo(
                id: 1000 + index,
                number: 500 + index,
                title: "Sample pull request \(index)",
                author: .init(login: "user\(index)", avatarURL: nil),
                repoFullName: "apple/swift",
                url: URL(string: "https://github.com/apple/swift/pull/\(500 + index)")!,
                isDraft: false,
                createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
                mergeable: true,
                mergeState: "blocked",
                sourceIDs: []
            )
        }

        var problems: [String] = []

        // WidgetKit legt den Inhalt mit System-Content-Margins in die Kachel;
        // der Offscreen-Render bildet diese Margins nach.
        func pngData<V: View>(_ view: V, size: CGSize) -> Data? {
            let content = ZStack {
                WidgetBackground()
                view.padding(16)
            }
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, .dark)

            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            guard let cgImage = renderer.cgImage else { return nil }
            return NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
        }

        func save<V: View>(_ view: V, size: CGSize, name: String) -> ImageStats? {
            guard let data = pngData(view, size: size) else { return nil }
            try? data.write(to: outputDirectory.appendingPathComponent("\(name).png"))
            return ImageStats(data: data)
        }

        func background(size: CGSize, name: String) -> ImageStats? {
            save(WidgetBackground(), size: size, name: "background-\(name)")
        }

        func pad(_ text: String, _ width: Int) -> String {
            text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
        }

        print("RepoCheck Widget-Render-Check")
        print("Erwartet: klein 3 offen/2 bereit, mittel 3 offen/2 bereit, groß 3 offen/2 Repos")
        print("")

        var baselinePixels: [String: [UInt8]] = [:]
        for (name, size) in [("small", smallSize), ("medium", mediumSize), ("large", largeSize)] {
            guard let stats = background(size: size, name: name) else {
                problems.append("Hintergrund \(name) konnte nicht gerendert werden")
                continue
            }
            baselinePixels[name] = stats.pixels
        }

        func check<V: View>(_ view: V, size: CGSize, name: String, baseline: String, expect: String) -> ImageStats? {
            guard let stats = save(view, size: size, name: name) else {
                problems.append("\(name): kein Bild (ImageRenderer lieferte nil)")
                return nil
            }
            let expectedWidth = Int(size.width * 2)
            let expectedHeight = Int(size.height * 2)
            if stats.width != expectedWidth || stats.height != expectedHeight {
                problems.append("\(name): Größe \(stats.width)x\(stats.height), erwartet \(expectedWidth)x\(expectedHeight)")
            }
            let difference = stats.difference(from: baselinePixels[baseline] ?? [])
            if difference < 0.01 {
                problems.append(String(format: "%@: nur %.3f%% der Pixel vom Hintergrund verschieden – Inhalt fehlt?", name, difference * 100))
            }
            if stats.distinctColors < 20 {
                problems.append("\(name): nur \(stats.distinctColors) Farben – wirkt leer")
            }
            print("\(pad(name, 9)) \(stats.width)x\(stats.height)  gezeichnet \(String(format: "%6.2f", difference * 100))%  Farben \(stats.distinctColors)  grün \(stats.greenPixels)  blau \(stats.bluePixels)  \(expect)  sha \(stats.sha.prefix(12))")
            return stats
        }

        // Eine Organisation zeigt ihre Repositories einzeln; die Repositories mit den
        // meisten offenen PRs stehen oben.
        var orgSnapshot = RepoCheckSnapshot.sample
        let orgID = UUID()
        func orgPull(_ number: Int, repo: String, ready: Bool) -> PullRequestInfo {
            PullRequestInfo(
                id: number,
                number: number,
                title: "Sample pull request \(number)",
                author: .init(login: "user\(number)", avatarURL: nil),
                repoFullName: repo,
                url: URL(string: "https://github.com/\(repo)/pull/\(number)")!,
                isDraft: false,
                createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
                mergeable: true,
                mergeState: ready ? "clean" : "blocked",
                sourceIDs: [orgID]
            )
        }
        orgSnapshot.summaries = [
            SourceSummary(id: orgID, kind: .organization, title: "github", openCount: 4, readyCount: 1, repoCount: 3, error: nil)
        ]
        orgSnapshot.pulls = [
            orgPull(1, repo: "github/hub", ready: true),
            orgPull(2, repo: "github/hub", ready: false),
            orgPull(3, repo: "github/cli", ready: false),
            orgPull(4, repo: "github/docs", ready: false)
        ]

        let orgRows = orgSnapshot.widgetRows
        let orgTitles = orgRows.map(\.title)
        let expectedTitles = ["github/hub", "github/cli", "github/docs"]
        print("Organisation github, Zeilen oben zuerst: \(orgTitles.joined(separator: ", "))")
        if orgTitles != expectedTitles {
            problems.append("Organisation: Zeilen \(orgTitles.joined(separator: ", ")), erwartet \(expectedTitles.joined(separator: ", "))")
        }
        if orgTitles.contains("github") {
            problems.append("Organisation erscheint noch als eigene Zeile")
        }
        if orgRows.first?.openCount != 2 {
            problems.append("Organisation: oberste Zeile zählt \(orgRows.first?.openCount ?? -1) PRs, erwartet 2")
        }

        // Ohne offene Pull Requests bleibt die Liste leer.
        var noPullSnapshot = RepoCheckSnapshot.sample
        noPullSnapshot.summaries = []
        noPullSnapshot.pulls = []
        let noPullTitles = noPullSnapshot.widgetRows.map(\.title)
        print("Ohne offene PRs, Zeilen: \(noPullTitles.count)")
        if !noPullTitles.isEmpty {
            problems.append("ohne offene PRs: \(noPullTitles.count) Zeilen statt 0 (\(noPullTitles.joined(separator: ", ")))")
        }

        let small = check(SmallWidgetView(snapshot: snapshot), size: smallSize, name: "small", baseline: "small", expect: "3 offen / 2 bereit")
        let medium = check(MediumWidgetView(snapshot: snapshot), size: mediumSize, name: "medium", baseline: "medium", expect: "3 offen / 2 bereit")
        let large = check(LargeWidgetView(snapshot: snapshot), size: largeSize, name: "large", baseline: "large", expect: "3 offen / 2 Repos")
        let empty = check(EmptyWidgetView(), size: mediumSize, name: "empty", baseline: "medium", expect: "Leerzustand")
        let alt = check(SmallWidgetView(snapshot: altSnapshot), size: smallSize, name: "small-alt", baseline: "small", expect: "41 offen / 0 bereit")
        let orgSmall = check(SmallWidgetView(snapshot: orgSnapshot), size: smallSize, name: "small-org", baseline: "small", expect: "4 offen / 1 bereit")
        let orgMedium = check(MediumWidgetView(snapshot: orgSnapshot), size: mediumSize, name: "medium-org", baseline: "medium", expect: "3 Repo-Zeilen")
        let orgLarge = check(LargeWidgetView(snapshot: orgSnapshot), size: largeSize, name: "large-org", baseline: "large", expect: "3 Repo-Zeilen")
        let noPullMedium = check(MediumWidgetView(snapshot: noPullSnapshot), size: mediumSize, name: "medium-empty", baseline: "medium", expect: "leer")
        let noPullLarge = check(LargeWidgetView(snapshot: noPullSnapshot), size: largeSize, name: "large-empty", baseline: "large", expect: "leer")

        if let small, let medium, let large {
            if Set([small.sha, medium.sha, large.sha]).count != 3 {
                problems.append("klein/mittel/groß liefern identische Bilder")
            }
        }
        if let small, let alt, small.sha == alt.sha {
            problems.append("klein mit 3 und 41 offenen PRs liefert dasselbe Bild – Zahl wird nicht gezeichnet")
        }
        if let small, let empty, small.sha == empty.sha {
            problems.append("Daten- und Leerzustand sehen identisch aus")
        }
        if let medium, medium.greenPixels < 10 {
            problems.append("mittel: keine grünen Pixel (Bereit-Badge fehlt)")
        }
        if let large, large.greenPixels < 10 {
            problems.append("groß: keine grünen Pixel (Bereit-Zähler fehlt)")
        }
        if let small, small.bluePixels < 5 {
            problems.append("klein: keine blauen Pixel (Akzent fehlt)")
        }
        if let orgMedium, let medium, orgMedium.sha == medium.sha {
            problems.append("mittel: Repos einer Organisation sehen aus wie Quellen")
        }
        if let orgLarge, let large, orgLarge.sha == large.sha {
            problems.append("groß: Repos einer Organisation sehen aus wie Quellen")
        }
        if let orgSmall, let small, orgSmall.sha == small.sha {
            problems.append("klein: Organisation liefert dasselbe Bild wie die Beispiel-Quellen")
        }
        if let noPullMedium, let medium, noPullMedium.sha == medium.sha {
            problems.append("mittel: ohne PRs sieht aus wie mit PRs")
        }
        if let noPullLarge, let large, noPullLarge.sha == large.sha {
            problems.append("groß: ohne PRs sieht aus wie mit PRs")
        }

        print("")
        if problems.isEmpty {
            print("ERGEBNIS: OK – alle Widget-Größen rendern nicht-leeren, unterschiedlichen Inhalt.")
            print("Bilder: build/widget-render/")
        } else {
            print("ERGEBNIS: FEHLER")
            for problem in problems {
                print("  - \(problem)")
            }
            exit(1)
        }
    }
}

// MARK: - Pixel analysis

struct ImageStats {
    let width: Int
    let height: Int
    let pixels: [UInt8]
    let distinctColors: Int
    let greenPixels: Int
    let bluePixels: Int
    let sha: String

    init?(data: Data) {
        guard let image = NSImage(data: data),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let width = cgImage.width
        let height = cgImage.height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(
            data: &buffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var colors = Set<UInt32>()
        var green = 0
        var blue = 0
        var index = 0
        while index < buffer.count {
            let r = Int(buffer[index])
            let g = Int(buffer[index + 1])
            let b = Int(buffer[index + 2])
            colors.insert(UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b))
            if g > 110 && g > r + 30 && g > b + 30 { green += 1 }
            if b > 140 && b > r + 40 && b > g + 20 { blue += 1 }
            index += 4
        }

        self.width = width
        self.height = height
        self.pixels = buffer
        self.distinctColors = colors.count
        self.greenPixels = green
        self.bluePixels = blue
        self.sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Fraction of pixels that differ noticeably from the reference image.
    func difference(from reference: [UInt8]) -> Double {
        guard !reference.isEmpty, reference.count == pixels.count else { return 0 }
        var changed = 0
        var index = 0
        while index < pixels.count {
            let dr = abs(Int(pixels[index]) - Int(reference[index]))
            let dg = abs(Int(pixels[index + 1]) - Int(reference[index + 1]))
            let db = abs(Int(pixels[index + 2]) - Int(reference[index + 2]))
            if dr + dg + db > 24 { changed += 1 }
            index += 4
        }
        return Double(changed) / Double(pixels.count / 4)
    }
}

import SwiftUI
import UIKit

/// Extracts a rich 3-color ambient aura from album artwork (inspired by Aeri's Kawarp & `CoverBackdrop.kt`).
struct CoverPalette: Equatable, Sendable {
    let primary: Color
    let secondary: Color
    let deep: Color
    let accent: Color

    static let fallback = CoverPalette(
        primary: Color(red: 0.24, green: 0.16, blue: 0.34),
        secondary: Color(red: 0.14, green: 0.18, blue: 0.30),
        deep: Color(red: 0.05, green: 0.04, blue: 0.07),
        accent: Color(red: 1.0, green: 0.24, blue: 0.34)
    )
}

@MainActor
final class CoverColorExtractor: ObservableObject {
    static let shared = CoverColorExtractor()

    @Published private(set) var currentPalette: CoverPalette = .fallback
    private var cache: [String: CoverPalette] = [:]
    private var activeTrackId: String?

    func update(for track: Track?) {
        guard let track else {
            activeTrackId = nil
            currentPalette = .fallback
            return
        }
        guard activeTrackId != track.id else { return }
        activeTrackId = track.id

        if let cached = cache[track.id] {
            currentPalette = cached
            return
        }

        let trackId = track.id
        let localURL = DownloadManager.shared.localArtworkURL(for: trackId)
        let candidates = track.artworkCandidates

        Task { [weak self] in
            var uiImage: UIImage?
            if let localURL, let d = try? Data(contentsOf: localURL), let img = UIImage(data: d) {
                uiImage = img
            } else if !candidates.isEmpty {
                uiImage = await ArtworkImageCache.shared.load(urls: candidates)
            }
            guard let cg = uiImage?.cgImage,
                  let palette = await Task.detached(priority: .utility, operation: {
                      Self.analyze(cgImage: cg)
                  }).value else { return }

            guard let self else { return }
            self.cache[trackId] = palette
            if self.cache.count > 40 {
                self.cache.removeAll()
                self.cache[trackId] = palette
            }
            if self.activeTrackId == trackId {
                self.currentPalette = palette
            }
        }
    }

    /// Pre-computes Kawarp ambient palettes for upcoming/adjacent tracks so backgrounds transition in 0ms on skip.
    func prefetch(tracks: [Track]) {
        for track in tracks.prefix(3) {
            let trackId = track.id
            if cache[trackId] != nil { continue }
            let localURL = DownloadManager.shared.localArtworkURL(for: trackId)
            let candidates = track.artworkCandidates

            Task(priority: .utility) { [weak self] in
                var uiImage: UIImage?
                if let localURL, let d = try? Data(contentsOf: localURL), let img = UIImage(data: d) {
                    uiImage = img
                } else if !candidates.isEmpty {
                    uiImage = await ArtworkImageCache.shared.load(urls: candidates)
                }
                guard let cg = uiImage?.cgImage,
                      let palette = await Task.detached(priority: .utility, operation: {
                          Self.analyze(cgImage: cg)
                      }).value else { return }

                guard let self else { return }
                self.cache[trackId] = palette
                if self.cache.count > 48 {
                    self.cache.removeAll()
                    self.cache[trackId] = palette
                }
                if self.activeTrackId == trackId {
                    self.currentPalette = palette
                }
            }
        }
    }

    private nonisolated static func analyze(cgImage cg: CGImage) -> CoverPalette? {
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))

        // Bucket pixels into hue bins weighted by saturation & mid-luminance
        struct Bucket {
            var r: Double = 0
            var g: Double = 0
            var b: Double = 0
            var weight: Double = 0
        }
        var bins = Array(repeating: Bucket(), count: 12)
        var sumR = 0.0, sumG = 0.0, sumB = 0.0, sumW = 0.0

        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255.0
            let g = Double(pixels[i + 1]) / 255.0
            let b = Double(pixels[i + 2]) / 255.0
            let maxC = max(r, g, b)
            let minC = min(r, g, b)
            let delta = maxC - minC
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
            let sat = maxC > 0.001 ? delta / maxC : 0

            sumR += r; sumG += g; sumB += b; sumW += 1

            // Skip near-black / near-white for vibrant color extraction
            if lum < 0.08 || lum > 0.94 { continue }
            var hue = 0.0
            if delta > 0.001 {
                if maxC == r {
                    hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0)
                } else if maxC == g {
                    hue = (b - r) / delta + 2.0
                } else {
                    hue = (r - g) / delta + 4.0
                }
                hue /= 6.0
                if hue < 0 { hue += 1.0 }
            }
            let bin = min(11, max(0, Int(hue * 12.0)))
            let w = 0.2 + sat * sat * 2.5 * (1.0 - abs(lum - 0.52))
            bins[bin].r += r * w
            bins[bin].g += g * w
            bins[bin].b += b * w
            bins[bin].weight += w
        }

        let sorted = bins.filter { $0.weight > 0.1 }.sorted { $0.weight > $1.weight }

        func tuned(_ b: Bucket, minBri: Double, maxBri: Double, satBoost: Double) -> Color {
            let r = b.r / b.weight
            let g = b.g / b.weight
            let bl = b.b / b.weight
            var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
            UIColor(red: r, green: g, blue: bl, alpha: 1).getHue(&h, saturation: &s, brightness: &v, alpha: &a)
            let ns = min(0.88, max(0.18, Double(s) * satBoost))
            let nv = min(maxBri, max(minBri, Double(v)))
            return Color(hue: Double(h), saturation: ns, brightness: nv)
        }

        let primary: Color
        let secondary: Color
        let deep: Color
        let accent: Color

        if let first = sorted.first {
            primary = tuned(first, minBri: 0.30, maxBri: 0.62, satBoost: 1.25)
            accent = tuned(first, minBri: 0.68, maxBri: 0.96, satBoost: 1.15)
            if sorted.count > 1 {
                secondary = tuned(sorted[1], minBri: 0.22, maxBri: 0.50, satBoost: 1.15)
            } else {
                secondary = tuned(first, minBri: 0.18, maxBri: 0.38, satBoost: 0.95)
            }
            deep = tuned(first, minBri: 0.06, maxBri: 0.14, satBoost: 0.7)
        } else if sumW > 0 {
            let avg = Bucket(r: sumR, g: sumG, b: sumB, weight: sumW)
            primary = tuned(avg, minBri: 0.22, maxBri: 0.45, satBoost: 1.0)
            secondary = tuned(avg, minBri: 0.14, maxBri: 0.32, satBoost: 0.8)
            deep = Color(red: 0.05, green: 0.04, blue: 0.07)
            accent = Color(red: 0.95, green: 0.26, blue: 0.36)
        } else {
            return .fallback
        }

        return CoverPalette(primary: primary, secondary: secondary, deep: deep, accent: accent)
    }
}

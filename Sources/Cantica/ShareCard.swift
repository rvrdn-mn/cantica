import AppKit
import SwiftUI

/// A lyric card to share: the line as a constellation over the cover.
struct ShareCardView: View {
    let cover: NSImage?
    let line: LyricLine?
    let title: String
    let artist: String

    var body: some View {
        ZStack {
            Color.black
            if let cover {
                Image(nsImage: cover).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 540, height: 675).clipped().blur(radius: 36).opacity(0.75)
            }
            LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.65)], startPoint: .top, endPoint: .bottom)
            VStack(spacing: 26) {
                Spacer()
                if let line {
                    ConstellationView(line: line, lit: line.words.count - 1, accent: Color(red: 1, green: 0.95, blue: 0.87), height: 90)
                        .frame(width: 440)
                    Text(line.text)
                        .font(.system(size: 30, weight: .semibold)).tracking(-0.5)
                        .foregroundStyle(.white).multilineTextAlignment(.center)
                        .shadow(color: .black.opacity(0.4), radius: 12)
                        .padding(.horizontal, 36)
                }
                Spacer()
                HStack(spacing: 12) {
                    ArtView(image: cover, size: 52, corner: 11)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        Text(artist).font(.system(size: 13)).opacity(0.7).lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    Spacer()
                    Text("Cantica").font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.45))
                }
                .padding(.horizontal, 30)
                .padding(.bottom, 30)
            }
        }
        .frame(width: 540, height: 675)
        .environment(\.colorScheme, .dark)
    }
}

enum ShareCard {
    /// Renders the card, copies it to the clipboard and saves it in Pictures.
    @MainActor
    static func make(cover: NSImage?, line: LyricLine?, title: String, artist: String) -> Bool {
        let r = ImageRenderer(content: ShareCardView(cover: cover, line: line, title: title, artist: artist))
        r.scale = 2 // 1080 × 1350, Instagram's portrait size
        guard let cg = r.cgImage, let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(png, forType: .png)
        let dir = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("Cantica")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = (title.isEmpty ? "Lyric" : title).replacingOccurrences(of: "/", with: "-")
        try? png.write(to: dir.appendingPathComponent("\(name) \(Int(Date().timeIntervalSince1970)).png"))
        return true
    }
}

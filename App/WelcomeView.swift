import AppKit
import SwiftUI

struct WelcomeView: View {
    let openPanel: () -> Void
    let stackImages: () -> Void
    let startMosaic: () -> Void
    let buildMasters: () -> Void
    let openURLs: ([URL]) -> Void

    @State private var isDropTarget = false

    var body: some View {
        VStack(spacing: 22) {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color(red: 7 / 255, green: 16 / 255, blue: 24 / 255))
                Image("SeizaMark")
                    .resizable()
                    .scaledToFit()
                    .padding(10)
            }
            .frame(width: 92, height: 92)
            .shadow(color: .black.opacity(0.18), radius: 12, y: 5)
            .accessibilityHidden(true)
            Text("Seiza Desktop")
                .font(.system(size: 34, weight: .semibold, design: .rounded))
            Text("Browse, stack and plate-solve astronomy images")
                .font(.title3)
                .foregroundStyle(.secondary)
            Button("Open…") {
                openPanel()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            HStack {
                Button("Stack Images…", action: stackImages)
                Button("Mosaic…", action: startMosaic)
                    .help("Stack overlapping light frames or stacked panels as an expanded mosaic")
                Button("Build Calibration Masters…", action: buildMasters)
            }
            Text("Drop images, a folder, or a TXT/CSV image list here")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(.tint, style: StrokeStyle(lineWidth: 3, dash: [8]))
                .padding(20)
                .opacity(isDropTarget ? 1 : 0)
        }
        .dropDestination(for: URL.self) { urls, _ in
            openURLs(urls)
            return !urls.isEmpty
        } isTargeted: { isDropTarget = $0 }
    }
}

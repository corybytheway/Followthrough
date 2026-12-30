// Created by Cory McCabe
#if os(iOS)
import SwiftUI

private struct GuidePanel<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity)
            .padding(20)
            .background {
                ZStack {
                    LinearGradient(colors: [.followNavy, Color(hex: "314873"), Color(hex: "13665E")],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Canvas { context, size in
                        let arc = CGRect(x: size.width * 0.23, y: 4, width: size.width, height: size.width)
                        context.stroke(Path(ellipseIn: arc), with: .color(.white.opacity(0.12)), lineWidth: 1)
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 23))
            .contentShape(.rect(cornerRadius: 23))
            .accessibilityHidden(true)
    }
}

struct CapturePromptPreview: View {
    var body: some View {
        GuidePanel {
            VStack(spacing: 12) {
                HStack(spacing: 6) {
                    Image(.followthroughMark).foregroundStyle(Color.followMint)
                    Text("Capture task").font(.caption.bold())
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .foregroundStyle(.white)
                .background(.black, in: Capsule())

                VStack(spacing: 9) {
                    HStack(spacing: 3) {
                        Capsule().fill(.blue).frame(width: 2, height: 17)
                        Text("What do you need to do?").foregroundStyle(Color(hex: "536477"))
                        Spacer(minLength: 0)
                    }
                    .padding(11)
                    .background(.white.opacity(0.9), in: Capsule())

                    HStack {
                        Text("Cancel")
                            .foregroundStyle(Color.followNavy)
                            .frame(maxWidth: .infinity, minHeight: 35)
                            .background(Color.followNavy.opacity(0.1), in: Capsule())
                        Text("Done")
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, minHeight: 35)
                            .background(Color(hex: "0873DE"), in: Capsule())
                    }
                    .fontWeight(.semibold)
                }
                .font(.footnote)
                .padding(10)
                .background(Color(hex: "E7EEF5"), in: .rect(cornerRadius: 26))
                .shadow(color: .black.opacity(0.12), radius: 9, y: 4)
            }
            .frame(maxWidth: 285)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
        }
    }
}

enum GuideIllustration: Hashable {
    case addControl, runShortcut, choose, prompt
    case emptySlot, lockShortcut, lockChoose, lockPrompt
    case saveShortcut, shortcutLogo, touchSettings, gesture
}

struct GuideArtwork: View {
    let illustration: GuideIllustration

    var body: some View {
        GuidePanel {
            VStack(spacing: 12) {
                switch illustration {
                case .addControl:
                    GuideScreenshot(.guideControlCenter, top: 0, height: 0.60, ring: CGRect(x: 0.054, y: 0.028, width: 0.15, height: 0.14))
                    Text("Tap +, then Add a Control")
                case .runShortcut:
                    GuideScreenshot(.guideRunShortcut, top: 0.16, height: 0.69, ring: CGRect(x: 0.044, y: 0.55, width: 0.435, height: 0.26))
                    Text("Look under Shortcuts")
                case .choose:
                    GuideScreenshot(.guideChoose, top: 0.616, height: 0.52, ring: CGRect(x: 0.66, y: 0.90, width: 0.22, height: 0.18))
                    Text("Followthrough → Capture task")
                case .emptySlot:
                    GuideScreenshot(.guideLockScreen, top: 1.57, height: 0.60, ring: CGRect(x: 0.07, y: 1.85, width: 0.24, height: 0.24))
                    Text("Use a bottom corner")
                case .lockShortcut:
                    GuideScreenshot(.guideLockControls, top: 0.14, height: 0.54, ring: CGRect(x: 0.25, y: 0.38, width: 0.26, height: 0.27))
                    Text("Look for the stacked shapes")
                case .lockChoose:
                    GuideScreenshot(.guideLockChoose, top: 0.80, height: 0.64, ring: CGRect(x: 0.67, y: 1.06, width: 0.22, height: 0.18))
                    Text("Followthrough → Capture task")
                case .prompt:
                    GuideScreenshot(.guidePrompt, top: 0.13, height: 0.46)
                case .lockPrompt:
                    GuideScreenshot(.guideLockPrompt, top: 0, height: 0.59)
                case .saveShortcut, .shortcutLogo:
                    CaptureShortcutPreview(showsLogo: illustration == .shortcutLogo)
                case .touchSettings:
                    BackTapExample(title: "Accessibility", first: "Touch", second: "Back Tap", symbol: "hand.tap")
                case .gesture:
                    BackTapExample(title: "Back Tap", first: "Double Tap", second: "Triple Tap", symbol: "iphone")
                    Text("Choose either gesture")
                }
            }
            .frame(maxWidth: 330, minHeight: 175)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
        }
    }
}

// All measurements use the original screen width as a unit so the highlight
// stays on the same control across device sizes and orientations.
private struct GuideScreenshot: View {
    let image: ImageResource
    let top: CGFloat
    let height: CGFloat
    let ring: CGRect?

    init(_ image: ImageResource, top: CGFloat, height: CGFloat, ring: CGRect? = nil) {
        self.image = image
        self.top = top
        self.height = height
        self.ring = ring
    }

    var body: some View {
        Color.clear
            .aspectRatio(1 / height, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    let width = proxy.size.width
                    Image(image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: width, height: proxy.size.height, alignment: .top)
                        .offset(y: -top * width)
                    if let ring {
                        RoundedRectangle(cornerRadius: 13)
                            .stroke(Color.followMint, lineWidth: 2.5)
                            .shadow(color: .black.opacity(0.55), radius: 1)
                            .frame(width: ring.width * width, height: ring.height * width)
                            .offset(x: ring.minX * width, y: (ring.minY - top) * width)
                    }
                }
            }
            .clipShape(.rect(cornerRadius: 18))
    }
}

private struct CaptureShortcutPreview: View {
    let showsLogo: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            HStack {
                if showsLogo {
                    Image(.followthroughMark)
                        .font(.headline)
                        .foregroundStyle(Color.followMint)
                        .frame(width: 30, height: 30)
                        .background(Color.followNavy, in: .rect(cornerRadius: 7))
                } else {
                    Image(systemName: "figure.run")
                        .font(.title2.weight(.semibold))
                }
                Spacer()
                Image(systemName: "ellipsis")
                    .font(.subheadline.bold())
                    .frame(width: 26, height: 26)
                    .background(.white.opacity(0.2), in: Circle())
            }
            Text("Followthrough Quick Capture")
                .font(.headline)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: 194)
        .background(Color(hex: "00BFA5").gradient, in: .rect(cornerRadius: 23))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
    }
}

private struct BackTapExample: View {
    let title: LocalizedStringResource
    let first: LocalizedStringResource
    let second: LocalizedStringResource
    let symbol: String

    var body: some View {
        VStack(spacing: 14) {
            Label { Text(title) } icon: { Image(systemName: symbol).foregroundStyle(Color.followMint) }
            VStack(spacing: 0) {
                ExampleRow(label: first)
                Divider()
                ExampleRow(label: second)
            }
            .foregroundStyle(Color.primary)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
        }
    }

    private struct ExampleRow: View {
        let label: LocalizedStringResource

        var body: some View {
            HStack {
                Text(label)
                Spacer()
                Image(systemName: "chevron.forward").font(.footnote).foregroundStyle(.secondary)
            }
            .padding(14)
        }
    }
}
#endif

import AppKit
import IOKit.pwr_mgt
import SwiftUI

final class Utilities: ObservableObject {
    @Published var awake = false
    @Published var notice: String?
    @Published var color: NSColor?
    private(set) var choosing = false
    private var slot: IOPMAssertionID = 0
    func keepAwake() {
        if awake { IOPMAssertionRelease(slot); awake = false; notice = nil; return }
        awake = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "AI PowerTools: keep awake" as CFString, &slot) == kIOReturnSuccess
        notice = awake ? L("Your screen stays on until you turn this off.") : L("Could not keep your Mac awake.")
    }
    static func hex(_ k: NSColor) -> String { let c = k.usingColorSpace(.sRGB) ?? .black; return String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded())) }
    func pipet() { choosing = true; NSColorSampler().show { [weak self] k in DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.choosing = false }; guard let k else { return }; self?.color = k; copyText(Self.hex(k)); self?.notice = L("\(Self.hex(k)) copied to your clipboard.") } }
    /// Pick an area, recognise its text locally, copy it. The screenshot itself is deleted right away.
    func textFromScreen() {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        DispatchQueue.global(qos: .userInitiated).async {
            run("/usr/sbin/screencapture", ["-i", "-x", u.path])
            let er = FileManager.default.fileExists(atPath: u.path), r = er ? readAttachment(u) : nil
            try? FileManager.default.removeItem(at: u)
            DispatchQueue.main.async {
                switch r { case .success(let b)?: copyText(b.text); self.notice = L("Copied: \(b.text.prefix(80))")
                case .failure?: self.notice = L("No text found in that area. If you only see your wallpaper, allow access in Privacy > Screen Recording.")
                case nil: self.notice = nil }
            }
        }
    }
}
struct ToolTile: Identifiable { var id: String { title }; let icon: String, title: String, explanation: String; var on = false; let act: () -> Void }
struct ToolsView: View {
    @ObservedObject var g: Utilities
    @ObservedObject var inst = AppSettings.shared
    let extra: [ToolTile], dismiss: () -> Void
    var body: some View {
        let l = [ToolTile(icon: g.awake ? "cup.and.saucer.fill" : "cup.and.saucer", title: L("Keep awake"), explanation: g.awake ? L("On") : L("Keep the screen on"), on: g.awake) { g.keepAwake() },
                 ToolTile(icon: "eyedropper", title: L("Pick colour"), explanation: g.color.map(Utilities.hex) ?? L("Copies the colour code")) { g.pipet() },
                 ToolTile(icon: "text.viewfinder", title: L("Text from screen"), explanation: L("Select an area, copy its text")) { dismiss(); g.textFromScreen() }] + extra
        Page(o: .tools, subtitle: L("Handy helpers"), dismiss: dismiss) { EmptyView() } content: {
            ScrollView { VStack(spacing: 10) {
                if let m = g.notice { Text(m).font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading).padding(10).background(C.chip, in: RoundedRectangle(cornerRadius: 10)) }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                    ForEach(l) { t in
                        Button(action: t.act) {
                            VStack(alignment: .leading, spacing: 4) {
                                Image(systemName: t.icon).font(.system(size: 20)).foregroundStyle(t.on ? .white : Feature.tools.color).frame(height: 26)
                                Spacer(minLength: 0)
                                Text(t.title).font(.system(size: 13, weight: .semibold)); Text(t.explanation).font(.system(size: 11)).opacity(0.7).lineLimit(1)
                            }.foregroundStyle(t.on ? .white : .primary).padding(12).frame(maxWidth: .infinity, minHeight: 98, alignment: .leading)
                            .background(t.on ? AnyShapeStyle(Feature.tools.color.gradient) : AnyShapeStyle(C.card), in: RoundedRectangle(cornerRadius: 14, style: .continuous)).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(t.on ? .isSelected : [])
                    }
                }
                if inst.d.windows { WindowsCard { g.notice = $0 } }
            }.padding(.horizontal, 16).padding(.bottom, 16) }
        }
    }
}
func utilitiesTest() -> [(String, Bool)] { [("tools: colour code", Utilities.hex(NSColor(srgbRed: 1, green: 0.5, blue: 0, alpha: 1)) == "#FF8000")] }

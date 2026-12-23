import AppKit
import SwiftUI

extension View {
    /// Liquid Glass on macOS 26 and later; the existing frosted material before that.
    @ViewBuilder func glass<V: InsettableShape>(_ v: V, tint: Color? = nil, responds: Bool = false) -> some View {
        if #available(macOS 26, *) { glassEffect(Glass.regular.tint(tint).interactive(responds), in: v) }
        else { background(tint ?? .clear, in: v).background(.regularMaterial, in: v).overlay(v.strokeBorder(Color.primary.opacity(0.12))) }
    }
}

enum Feature: String, CaseIterable, Identifiable {
    case chat, calendar, tasks, stickies, memos, bots, tools, system, security, settings
    /// `settings` is a button that opens the Settings window, not a page, so it cannot be hidden or moved.
    static let allCases: [Feature] = [.chat, .calendar, .tasks, .stickies, .memos, .bots, .tools, .system, .security]
    static var buttons: [Feature] { visible + [.settings] }
    var id: String { rawValue }
    var title: String { ["Chat", L("Calendar"), L("Tasks"), L("Sticky notes"), L("Voice memos"), "Bots", "Tools", "Dashboard", L("Security"), L("Settings")][nr] }
    var icon: String { ["bubble.left.and.text.bubble.right.fill", "calendar", "checklist", "pin.fill", "waveform", "person.crop.circle.badge.checkmark", "wrench.and.screwdriver.fill", "gauge.with.dots.needle.50percent", "checkmark.shield.fill", "gearshape.fill"][nr] }
    /// The user's order; anything not in it yet (a new feature) comes last.
    static func ordered(_ v: [String]) -> [Feature] { var r: [Feature] = []; for o in v.compactMap(Feature.init) + allCases where o != .settings && !r.contains(o) { r.append(o) }; return r }
    static func shift(_ l: [String], _ item: String, to: String) -> [String] {
        guard let a = l.firstIndex(of: item), let b = l.firstIndex(of: to), a != b else { return l }
        var r = l; r.remove(at: a); r.insert(item, at: b); return r
    }
    static var visible: [Feature] { ordered(AppSettings.shared.d.order).filter { $0 == .system || !AppSettings.shared.d.hidden.contains($0.rawValue) } }
    var nr: Int { Self.allCases.firstIndex(of: self) ?? Self.allCases.count }
    // Runs through the spectrum, like tabs in a binder. Dark enough for a white icon.
    var color: Color {
        let k: [(Double, Double, Double)] = [(0.29, 0.36, 0.86), (0.84, 0.22, 0.27), (0.90, 0.42, 0.10), (0.78, 0.55, 0.02), (0.76, 0.17, 0.50), (0.10, 0.45, 0.76), (0.45, 0.32, 0.72), (0.02, 0.52, 0.55), (0.16, 0.52, 0.27), (0.38, 0.41, 0.46)]
        return Color(red: k[nr].0, green: k[nr].1, blue: k[nr].2)
    }
}

final class Navigation: ObservableObject {
    @Published var mode = Feature(rawValue: UserDefaults.standard.string(forKey: "feature") ?? "") ?? .chat { didSet { UserDefaults.standard.set(mode.rawValue, forKey: "feature"); if mode != oldValue { switched(oldValue) } } }
    @Published var tabTop: CGFloat = 200
    @Published var recording = false
    var switched: (Feature) -> Void = { _ in }
}

enum TabMetrics { static let height: CGFloat = 44, gap: CGFloat = 3, narrow: CGFloat = 30, wide: CGFloat = 138
    static var total: CGFloat { CGFloat(Feature.buttons.count) * (height + gap) - gap }
    static func at(_ yFromTop: CGFloat) -> Feature? {
        let i = Int(floor(yFromTop / (height + gap))); let z = Feature.buttons; return z.indices.contains(i) ? z[i] : nil
    }
}

struct MaybeGlass<V: InsettableShape>: ViewModifier {     // no glass on glass: that causes coloured spots in the panel
    let on: Bool, shape: V
    @ViewBuilder func body(content: Content) -> some View { if on { content.glass(shape, responds: true) } else { content } }
}
struct TabButton: View {
    let o: Feature, wide: CGFloat, label: Bool, active: Bool, recording: Bool; var glass = true; let act: () -> Void
    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 13, bottomLeadingRadius: 13, style: .continuous)
        Button(action: act) {
            HStack(spacing: 9) {
                Image(systemName: recording && o == .memos ? "record.circle" : o.icon).font(.system(size: 14, weight: .semibold)).frame(width: 20)
                if label { Text(o.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).fixedSize().transition(.opacity); Spacer(minLength: 0) }
            }
            .foregroundStyle(.white).padding(.leading, label ? 11 : 0).frame(width: wide, height: TabMetrics.height)
            .background(LinearGradient(colors: [o.color.opacity(active ? 0.98 : 0.86), o.color.opacity(active ? 0.9 : 0.72)], startPoint: .top, endPoint: .bottom), in: shape)
            .modifier(MaybeGlass(on: glass, shape: shape))
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.5), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 0.8))
            .contentShape(shape)
        }.buttonStyle(.plain).help(o.title).accessibilityLabel(o.title).accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// The strip at the screen edge while the panel is closed.
final class EdgeStripModel: ObservableObject { @Published var open = false; let concealed = EdgeStrip.mode == "edge"; @Published var subtitle: Feature? }
struct EdgeStripView: View {
    @ObservedObject var m: EdgeStripModel
    @ObservedObject var nav: Navigation
    let choose: (Feature) -> Void
    var body: some View {
        VStack(alignment: .trailing, spacing: TabMetrics.gap) {
            ForEach(Feature.buttons) { o in
                TabButton(o: o, wide: m.open ? (m.subtitle == o ? TabMetrics.wide : TabMetrics.wide - 10) : TabMetrics.narrow, label: m.open, active: m.subtitle == o, recording: nav.recording) { choose(o) }
            }
        }.opacity(m.open || !m.concealed ? 1 : 0).offset(x: m.open || !m.concealed ? 0 : TabMetrics.wide)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .animation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.82), value: m.open)
        .animation(.easeOut(duration: 0.12), value: m.subtitle)
    }
}
/// Handles the mouse itself: works while the app is not active, and dragging moves the whole strip.
final class EdgeStripHost: NSHostingView<EdgeStripView> {
    let m: EdgeStripModel, area: NSRect, choose: (Feature) -> Void, moved: (Double) -> Void
    private var inside = false, start: CGFloat?, begin: CGFloat = 0, dragged = false
    init(_ nav: Navigation, _ s: NSRect, choose: @escaping (Feature) -> Void, moved: @escaping (Double) -> Void) {
        m = EdgeStripModel(); area = s; self.choose = choose; self.moved = moved
        super.init(rootView: EdgeStripView(m: m, nav: nav, choose: choose)); sizingOptions = []
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }
    @MainActor required init(rootView: EdgeStripView) { fatalError() }
    @MainActor required init?(coder: NSCoder) { nil }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func hitTest(_ p: NSPoint) -> NSView? { frame.contains(p) ? self : nil }
    private func subtitle(_ e: NSEvent) -> Feature? { let p = convert(e.locationInWindow, from: nil); return TabMetrics.at(isFlipped ? p.y : bounds.height - p.y) }
    private func width(_ b: CGFloat) { if let w = window { w.setFrame(NSRect(x: area.maxX - b, y: w.frame.minY, width: b, height: w.frame.height), display: true) } }
    override func mouseEntered(with e: NSEvent) {
        inside = true
        guard m.concealed, !m.open else { return out(e) }
        // Hidden tabs only appear when the mouse rests at the edge, not while dragging or using the scroll bar.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in if let s = self, s.inside, NSEvent.pressedMouseButtons == 0 { s.out(e) } }
    }
    private func out(_ e: NSEvent) { width(TabMetrics.wide); m.open = true; m.subtitle = subtitle(e) }
    override func mouseMoved(with e: NSEvent) { guard m.open else { return }; let o = subtitle(e); if o != m.subtitle { m.subtitle = o } }
    override func mouseExited(with e: NSEvent) { inside = false; if start == nil { shut() } }
    private func shut() {
        m.open = false; m.subtitle = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in if self?.m.open == false { self?.width(EdgeStrip.rest) } }
    }
    override func mouseDown(with e: NSEvent) { start = NSEvent.mouseLocation.y; begin = window?.frame.minY ?? 0; dragged = false }
    override func mouseDragged(with e: NSEvent) {
        guard let s = start, let w = window else { return }
        let d = NSEvent.mouseLocation.y - s
        if abs(d) > 5 { dragged = true }
        if dragged { w.setFrameOrigin(NSPoint(x: w.frame.minX, y: min(max(begin + d, area.minY), max(area.maxY - w.frame.height, area.minY)))) }
    }
    override func mouseUp(with e: NSEvent) {
        start = nil
        guard let w = window else { return }
        if dragged { moved(Double((w.frame.minY - area.minY) / max(area.height - w.frame.height, 1))) }
        else if m.open, w.frame.contains(NSEvent.mouseLocation), let o = subtitle(e) { shut(); choose(o); return }
        if !w.frame.contains(NSEvent.mouseLocation) { shut() }
    }
}

func stripFrame(_ v: NSRect, spot: Double, wide: CGFloat) -> NSRect {
    let h = min(TabMetrics.total, v.height)
    return NSRect(x: v.maxX - wide, y: v.minY + (v.height - h) * min(max(spot, 0), 1), width: wide, height: h)
}
final class EdgeStrip {
    private var panels: [(area: NSRect, p: NSPanel)] = []
    private let nav: Navigation, choose: (Feature) -> Void
    private var hidden: NSRect?
    static var spot: Double { UserDefaults.standard.object(forKey: "stripPosition") as? Double ?? 0.5 }
    /// "edge": hidden until the mouse touches the screen edge; "always": always visible; "off".
    static var mode: String { UserDefaults.standard.string(forKey: "tabMode") ?? (UserDefaults.standard.object(forKey: "strip") as? Bool == false ? "off" : "edge") }
    static var rest: CGFloat { mode == "edge" ? 3 : TabMetrics.narrow }
    func assign(_ s: String) { UserDefaults.standard.set(s, forKey: "tabMode"); build() }
    var on: Bool { get { Self.mode != "off" } set { assign(newValue ? "edge" : "off") } }
    init(_ n: Navigation, _ k: @escaping (Feature) -> Void) {
        nav = n; choose = k
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.build() }
    }
    func build() {
        panels.forEach { $0.p.orderOut(nil) }; panels = []
        guard on else { return }
        for s in NSScreen.screens {
            let v = s.visibleFrame
            let p = NSPanel(contentRect: stripFrame(v, spot: Self.spot, wide: Self.rest), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .floating; p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]      // not over full screen (video, presentation)
            p.hidesOnDeactivate = false; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false; p.ignoresMouseEvents = false; p.title = L("Tabs")
            p.contentView = EdgeStripHost(nav, v, choose: choose) { [weak self] n in UserDefaults.standard.set(n, forKey: "stripPosition"); DispatchQueue.main.async { self?.build() } }
            panels.append((v, p)); if v != hidden { p.orderFrontRegardless() }
        }
    }
    /// On the screen with the open panel, the tabs are attached to the panel itself.
    func hide(on v: NSRect?) {
        hidden = v
        for (s, p) in panels { if s == v { p.orderOut(nil) } else if !p.isVisible { p.orderFrontRegardless() } }
    }
}

/// Pinned, the panel stays open; otherwise it disappears as soon as you click somewhere else.
final class PinState: ObservableObject { static let shared = PinState(); @Published var on = UserDefaults.standard.bool(forKey: "pinned") { didSet { UserDefaults.standard.set(on, forKey: "pinned") } } }
struct PinButton: View {
    @ObservedObject var v = PinState.shared
    var body: some View { HeaderButton(v.on ? "pin.fill" : "pin", v.on ? L("Unpin: the panel closes when you click elsewhere (⌘P)") : L("Pin: the panel stays open (⌘P)"), on: v.on) { v.on.toggle() } }
}
struct HeaderButton: View {
    let icon: String, explanation: String; var on = false; let act: () -> Void
    init(_ i: String, _ u: String, on: Bool = false, _ a: @escaping () -> Void) { icon = i; explanation = u; self.on = on; act = a }
    var body: some View {
        Button(action: act) { Image(systemName: icon).font(.system(size: 14)).foregroundStyle(on ? C.accent : C.dim).frame(width: 28, height: 28).contentShape(Rectangle()) }.buttonStyle(.plain).help(explanation).accessibilityLabel(explanation)
    }
}
/// Fixed layout of every page: title in the colour of its tab, buttons on the right, content below.
struct Page<K: View, V: View>: View {
    let o: Feature, subtitle: String, dismiss: () -> Void
    @ViewBuilder let buttons: K
    @ViewBuilder let content: V
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Image(systemName: o.icon).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white).frame(width: 32, height: 32).background(o.color.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous)).padding(.trailing, 6).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) { Text(o.title).font(.system(size: 16, weight: .semibold)); Text(subtitle).font(.system(size: 11)).foregroundStyle(C.dim).lineLimit(1) }
                Spacer(minLength: 4)
                buttons
                PinButton()
                HeaderButton("xmark", L("Close (Esc)"), dismiss)
            }.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}
struct EmptyState: View {
    let icon: String, title: String, explanation: String; var iconButton: String?, act: () -> Void = {}
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 34, weight: .light)).foregroundStyle(C.dim)
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(explanation).font(.system(size: 12)).foregroundStyle(C.dim).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if let k = iconButton { Button(k, action: act).buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 4) }
        }.padding(30).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
func group(_ t: String, _ color: Color = C.dim) -> some View { Text(t).font(.system(size: 12, weight: .semibold)).foregroundStyle(color).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 10) }

func stripTest() -> [(String, Bool)] {
    let v = NSRect(x: 100, y: -500, width: 1000, height: 900)
    return [("tabs: inside the screen", stripFrame(v, spot: 0, wide: 30).minY == -500 && stripFrame(v, spot: 7, wide: 30).maxY == v.maxY && stripFrame(v, spot: 1, wide: 30).maxX == v.maxX),
            ("tabs: right tab under the mouse", TabMetrics.at(10) == .chat && TabMetrics.at(50) == .calendar && TabMetrics.at(TabMetrics.total - 1) == .settings && TabMetrics.at(TabMetrics.total - 48) == .security && Feature.ordered(["settings"]).first == .chat && TabMetrics.at(-5) == nil && TabMetrics.at(999) == nil)]
}

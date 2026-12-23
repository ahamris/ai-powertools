import AppKit
import ApplicationServices
import Carbon.HIToolbox
import SwiftUI

/// Arranges windows of other apps. Off by default; macOS asks permission for this (Accessibility).
enum WindowSlot: String, CaseIterable, Identifiable {
    case links, right, above, subtitle, topLeft, topRight, bottomLeft, bottomRight, vol, middle, screenArea, back
    var id: String { rawValue }
    private var nr: Int { Self.allCases.firstIndex(of: self)! }
    var title: String { [L("Left"), L("Right"), L("Top"), L("Bottom"), L("Top left"), L("Top right"), L("Bottom left"), L("Bottom right"), L("Fill"), L("Centre"), L("Other display"), L("Restore")][nr] }
    var icon: String { ["rectangle.lefthalf.filled", "rectangle.righthalf.filled", "rectangle.tophalf.filled", "rectangle.bottomhalf.filled", "rectangle.inset.topleft.filled", "rectangle.inset.topright.filled", "rectangle.inset.bottomleft.filled", "rectangle.inset.bottomright.filled", "rectangle.fill", "rectangle.center.inset.filled", "display.2", "arrow.uturn.backward"][nr] }
    var key: (code: Int, name: String) { [(kVK_LeftArrow, "←"), (kVK_RightArrow, "→"), (kVK_UpArrow, "↑"), (kVK_DownArrow, "↓"), (kVK_ANSI_U, "U"), (kVK_ANSI_I, "I"), (kVK_ANSI_J, "J"), (kVK_ANSI_K, "K"), (kVK_Return, "↩"), (kVK_ANSI_Equal, "="), (kVK_Tab, "⇥"), (kVK_Delete, "⌫")][nr] }
    /// Target area in the free part of the screen (origin bottom left). Left and right once more: 1/2, 2/3, 1/3.
    func slot(_ v: NSRect, now: NSRect) -> NSRect {
        let h = (v.width / 2).rounded(), t = (v.height / 2).rounded()
        func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ g: CGFloat) -> NSRect { NSRect(x: v.minX + x, y: v.minY + y, width: w, height: g) }
        func side(_ right: Bool) -> NSRect {
            let l = [1.0 / 2, 2.0 / 3, 1.0 / 3].map { d -> NSRect in let w = (v.width * d).rounded(); return r(right ? v.width - w : 0, 0, w, v.height) }
            return l.firstIndex { equal($0, now) }.map { l[($0 + 1) % 3] } ?? l[0]
        }
        switch self {
        case .links: return side(false)
        case .right: return side(true)
        case .above: return r(0, t, v.width, v.height - t)
        case .subtitle: return r(0, 0, v.width, t)
        case .topLeft: return r(0, t, h, v.height - t)
        case .topRight: return r(h, t, v.width - h, v.height - t)
        case .bottomLeft: return r(0, 0, h, t)
        case .bottomRight: return r(h, 0, v.width - h, t)
        case .vol: return v
        case .middle: let w = min(now.width, v.width), g = min(now.height, v.height); return r(((v.width - w) / 2).rounded(), ((v.height - g) / 2).rounded(), w, g)
        case .screenArea, .back: return now
        }
    }
}
/// Some apps round their size (a terminal to whole lines).
func equal(_ a: NSRect, _ b: NSRect) -> Bool { abs(a.minX - b.minX) < 24 && abs(a.width - b.width) < 24 && abs(a.height - b.height) < 40 }
/// Same position and proportions on another screen.
func relocate(_ r: NSRect, from a: NSRect, to b: NSRect) -> NSRect {
    NSRect(x: b.minX + (r.minX - a.minX) / a.width * b.width, y: b.minY + (r.minY - a.minY) / a.height * b.height, width: min(r.width / a.width, 1) * b.width, height: min(r.height / a.height, 1) * b.height).integral
}
/// macOS counts from the top left of the main screen here.
func rotate(_ r: NSRect, height: CGFloat) -> NSRect { NSRect(x: r.minX, y: height - r.maxY, width: r.width, height: r.height) }

final class WindowArranger {
    static let shared = WindowArranger()
    static var allowed: Bool { AXIsProcessTrusted() }
    static var other: String? { NSWorkspace.shared.runningApplications.first { ["com.knollsoft.Rectangle", "com.knollsoft.Hookshot", "com.crowdcafe.windowmagnet"].contains($0.bundleIdentifier ?? "") }?.localizedName }
    private var keys: [EventHotKeyRef] = [], old: [(AXUIElement, NSRect)] = []
    static func askAccess() { _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }
    func assign(_ on: Bool) {
        keys.forEach { UnregisterEventHotKey($0) }; keys = []
        guard on else { return }
        for (i, v) in WindowSlot.allCases.enumerated() {
            var r: EventHotKeyRef?
            if RegisterEventHotKey(UInt32(v.key.code), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x56505743, id: UInt32(100 + i)), GetApplicationEventTarget(), 0, &r) == noErr, let r { keys.append(r) } else { logLine("window shortcut \(v.rawValue) not available") }
        }
    }
    private func read(_ w: AXUIElement, _ k: String, _ t: AXValueType, _ p: UnsafeMutableRawPointer) -> Bool {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, k as CFString, &v) == .success, let v, CFGetTypeID(v) == AXValueGetTypeID() else { return false }
        return AXValueGetValue(v as! AXValue, t, p)
    }
    /// Returns an explanation when it does not work.
    @discardableResult func perform(_ k: WindowSlot) -> String? {
        guard Self.allowed else { Self.askAccess(); return L("First allow access in Privacy & Security > Accessibility.") }
        guard let a = NSWorkspace.shared.frontmostApplication, a.processIdentifier != getpid() else { return L("First click the window you want to move.") }
        let app = AXUIElementCreateApplication(a.processIdentifier); AXUIElementSetMessagingTimeout(app, 1)
        var f: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &f) == .success, let f, CFGetTypeID(f) == AXUIElementGetTypeID() else { return L("No window found.") }
        let w = f as! AXUIElement; var p = CGPoint.zero, s = CGSize.zero
        guard read(w, kAXPositionAttribute, .cgPoint, &p), read(w, kAXSizeAttribute, .cgSize, &s), let height = NSScreen.screens.first?.frame.maxY else { return L("This window cannot be moved.") }
        let now = rotate(NSRect(origin: p, size: s), height: height), displays = NSScreen.screens
        func part(_ c: NSScreen) -> CGFloat { let d = c.frame.intersection(now); return d.isNull ? 0 : d.width * d.height }
        guard let i = displays.indices.max(by: { part(displays[$0]) < part(displays[$1]) }) else { return nil }
        let known = old.firstIndex { CFEqual($0.0, w) }, target: NSRect
        switch k {
        case .back: guard let b = known else { return nil }; target = old.remove(at: b).1
        case .screenArea: guard displays.count > 1 else { return L("There is only one display.") }; target = relocate(now, from: displays[i].visibleFrame, to: displays[(i + 1) % displays.count].visibleFrame)
        default: target = k.slot(displays[i].visibleFrame, now: now)
        }
        if k != .back, known == nil { old.append((w, now)); if old.count > 40 { old.removeFirst() } }
        var r = rotate(target, height: height)
        // Size, position, size: otherwise an app may keep to the limits of the old screen.
        if let g = AXValueCreate(.cgSize, &r.size), let o = AXValueCreate(.cgPoint, &r.origin) {
            AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, g); let x = AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, o); AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, g)
            if x != .success { return L("This window cannot be moved.") }
        }
        return nil
    }
}
struct WindowsCard: View {
    let notify: (String?) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Arrange windows")).font(.system(size: 13, weight: .semibold))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 6), spacing: 6) {
                ForEach(WindowSlot.allCases) { v in
                    Button { notify(WindowArranger.shared.perform(v)) } label: {
                        VStack(spacing: 3) { Image(systemName: v.icon).font(.system(size: 17)); Text(verbatim: "⌃⌥" + v.key.name).font(.system(size: 10)).foregroundStyle(C.dim) }.frame(maxWidth: .infinity, minHeight: 44).background(C.chip, in: RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(v.title).accessibilityLabel(v.title)
                }
            }
        }.padding(12).background(C.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
func windowTest() -> [(String, Bool)] {
    let v = NSRect(x: 100, y: 50, width: 1500, height: 900), n = NSRect(x: 300, y: 300, width: 400, height: 300)
    let a = WindowSlot.links.slot(v, now: n), b = WindowSlot.links.slot(v, now: a), c = WindowSlot.links.slot(v, now: b), corners = [WindowSlot.topLeft, .topRight, .bottomLeft, .bottomRight].map { $0.slot(v, now: n) }
    return [("windows: left cycles 1/2, 2/3, 1/3", a.width == 750 && b.width == 1000 && c.width == 500 && equal(WindowSlot.links.slot(v, now: c), a)),
        ("windows: right touches the edge", WindowSlot.right.slot(v, now: n).maxX == v.maxX && WindowSlot.right.slot(v, now: n).height == 900),
        ("windows: four corners fill the screen", corners.reduce(0) { $0 + $1.width * $1.height } == v.width * v.height && corners.allSatisfy { v.contains($0) }),
        ("windows: other screen keeps proportions", relocate(NSRect(x: 0, y: 0, width: 500, height: 500), from: NSRect(x: 0, y: 0, width: 1000, height: 1000), to: NSRect(x: 1000, y: 100, width: 2000, height: 800)) == NSRect(x: 1000, y: 100, width: 1000, height: 400)),
        ("windows: conversion works both ways", rotate(rotate(n, height: 1117), height: 1117) == n)]
}

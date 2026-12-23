import AppKit
import PDFKit
import UniformTypeIdentifiers
import Vision

struct Attachment: Identifiable, Equatable { let id = UUID(); let name: String, text: String }

/// Extracts text from a file, locally. Images go through text recognition, so the model sees the text and not the picture itself.
func readAttachment(_ u: URL) -> Result<Attachment, AttachmentError> {
    let name = u.lastPathComponent, w = try? u.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey, .isRegularFileKey])
    guard w?.isRegularFile == true else { return .failure(.init(L("\(name) is not a regular file."))) }
    guard (w?.fileSize ?? 0) <= 30_000_000 else { return .failure(.init(L("\(name) is larger than 30 MB."))) }
    let t = w?.contentType ?? .data; var text = ""
    if t.conforms(to: .pdf) { text = PDFDocument(url: u)?.string ?? "" }
    else if t.conforms(to: .image) {
        let r = VNRecognizeTextRequest(); r.recognitionLevel = .accurate; let can = (try? r.supportedRecognitionLanguages()) ?? []; r.recognitionLanguages = (Locale.preferredLanguages + ["en-US"]).filter(can.contains)
        try? VNImageRequestHandler(url: u).perform([r])
        text = (r.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    } else if ["docx", "doc", "rtf", "odt"].contains(u.pathExtension.lowercased()) { text = (try? NSAttributedString(url: u, options: [:], documentAttributes: nil))?.string ?? "" }
    else { text = (try? String(contentsOf: u, encoding: .utf8)) ?? "" }
    text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? .failure(.init(L("\(name) contains no readable text."))) : .success(Attachment(name: name, text: text))
}
struct AttachmentError: Error { let text: String; init(_ t: String) { text = t } }

func attachmentTest() -> [(String, Bool)] {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: d) }
    let s = NSAttributedString(string: "Invoice 2041", attributes: [.font: NSFont.systemFont(ofSize: 48), .foregroundColor: NSColor.black])
    let i = NSImage(size: NSSize(width: 500, height: 120), flipped: false) { r in NSColor.white.setFill(); r.fill(); s.draw(at: NSPoint(x: 30, y: 30)); return true }
    let png = d.appendingPathComponent("a.png"), txt = d.appendingPathComponent("b.swift"), pdf = d.appendingPathComponent("c.pdf"), empty = d.appendingPathComponent("d.txt")
    try? NSBitmapImageRep(data: i.tiffRepresentation!)?.representation(using: .png, properties: [:])?.write(to: png)
    try? "let a = 1".write(to: txt, atomically: true, encoding: .utf8); try? "".write(to: empty, atomically: true, encoding: .utf8)
    var box = CGRect(x: 0, y: 0, width: 500, height: 120)
    if let c = CGContext(pdf as CFURL, mediaBox: &box, nil) {
        c.beginPDFPage(nil); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false); s.draw(at: NSPoint(x: 30, y: 30)); NSGraphicsContext.current = nil; c.endPDFPage(); c.closePDF()
    }
    func t(_ u: URL) -> String? { try? readAttachment(u).get().text }
    return [("attachment: text file", t(txt) == "let a = 1"), ("attachment: pdf", t(pdf)?.contains("Invoice 2041") == true), ("attachment: text in image", t(png)?.contains("2041") == true), ("attachment: empty file or folder refused", t(empty) == nil && t(d) == nil)]
}

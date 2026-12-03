import Foundation

// Experimental schema 24. Format research: gnnote (MIT), Jakub Fabrici,
// https://github.com/jakubfabrici/notability-goodnotes. See docs/GOODNOTES.md.
// Pure Foundation: no private frameworks, network, or runtime dependency.
enum GoodnotesArchive {
    static let scale = 132.0 / 72.0

    struct Ink {
        let points: [CGPoint]
        let width: CGFloat
        let rgba: [Double]
        let highlight: Bool
    }

    struct Picture {
        let rect: CGRect
        let png: Data
    }

    struct TextObject {
        let rect: CGRect
        let rtf: Data
    }

    struct Page {
        let size: CGSize
        let background: Data
        let pictures: [Picture]
        let ink: [Ink]
        let texts: [TextObject]
    }

    enum Failure: LocalizedError {
        case invalidPage, invalidObject, tooLarge
        var errorDescription: String? {
            switch self {
            case .invalidPage: return "Une page Goodnotes est vide ou invalide."
            case .invalidObject: return "Un objet ne peut pas être converti sans risque. Utilise l’export PDF."
            case .tooLarge: return "Le carnet dépasse la capacité de cet export Goodnotes."
            }
        }
    }

    private static func varint(_ value: UInt64) -> Data {
        var n = value
        var out = Data()
        while n >= 128 {
            out.append(UInt8(n & 127) | 128)
            n >>= 7
        }
        out.append(UInt8(n))
        return out
    }

    private static func le<T: FixedWidthInteger>(_ x: T) -> Data {
        var n = x.littleEndian
        return withUnsafeBytes(of: &n) { Data($0) }
    }

    private static func v(_ field: Int, _ value: UInt64) -> Data {
        varint(UInt64(field << 3)) + varint(value)
    }

    private static func b(_ field: Int, _ value: Data) -> Data {
        varint(UInt64((field << 3) | 2)) + varint(UInt64(value.count)) + value
    }

    private static func s(_ field: Int, _ value: String) -> Data {
        b(field, Data(value.utf8))
    }

    private static func f(_ field: Int, _ value: Double) -> Data {
        varint(UInt64((field << 3) | 5)) + le(Float(value).bitPattern)
    }

    private static func d(_ field: Int, _ value: Double) -> Data {
        varint(UInt64((field << 3) | 1)) + le(value.bitPattern)
    }

    private static func stream(_ records: [Data]) -> Data {
        var result = Data()
        for record in records {
            result.append(varint(UInt64(record.count)))
            result.append(record)
        }
        return result
    }

    private static func point(_ x: Double, _ y: Double) -> Data {
        f(1, x) + f(2, y)
    }

    private static func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> Data {
        b(1, point(x, y)) + b(2, point(w, h))
    }

    private static func finite(_ x: Double) -> Bool {
        x.isFinite && abs(x) < 1_000_000
    }

    private static func valid(_ r: CGRect) -> Bool {
        [r.minX, r.minY, r.width, r.height].allSatisfy { finite(Double($0)) }
            && r.width > 0 && r.height > 0
    }

    // One TPL constant-width stroke: quadratic segments through sampled on-curve points.
    // LZ4 blocks with a legal literal-only final sequence. ZIP is stored, not recompressed.
    static func strokeFrame(_ ink: Ink) throws -> Data {
        guard !ink.points.isEmpty, ink.points.count <= 1_000_000,
              finite(Double(ink.width)), ink.width > 0,
              ink.points.allSatisfy({ finite(Double($0.x)) && finite(Double($0.y)) })
        else { throw Failure.invalidObject }
        var pts = ink.points
        if pts.count == 1 { pts.append(CGPoint(x: pts[0].x + 0.16, y: pts[0].y)) }
        let format = Data("vuA(v)A(S(uu))A(S(uuuu))vA(f)\0".utf8)
        func coordinate(_ x: CGFloat) -> Data { le(Float(Double(x) * scale).bitPattern) }
        var payload = le(UInt16(2))
        payload.append(le(Float(Double(ink.width) * 2).bitPattern))
        payload.append(le(UInt32(pts.count)))
        payload.append(le(UInt16(0)))
        for _ in 1..<pts.count { payload.append(le(UInt16(1))) }
        payload.append(le(UInt32(1)))
        payload.append(coordinate(pts[0].x))
        payload.append(coordinate(pts[0].y))
        payload.append(le(UInt32(pts.count - 1)))
        for i in 1..<pts.count {
            let a = pts[i - 1], z = pts[i]
            payload.append(coordinate((a.x + z.x) / 2))
            payload.append(coordinate((a.y + z.y) / 2))
            payload.append(coordinate(z.x))
            payload.append(coordinate(z.y))
        }
        payload.append(le(UInt16(1)))
        payload.append(le(UInt32(0)))
        var raw = Data([116, 112, 108, 0])
        raw.append(le(UInt32(8 + format.count + payload.count)))
        raw.append(format)
        raw.append(payload)
        var framed = Data()
        for start in stride(from: 0, to: raw.count, by: 32_768) {
            let chunk = raw[start..<min(start + 32_768, raw.count)]
            var block = Data([UInt8(min(chunk.count, 15) << 4)])
            if chunk.count >= 15 {
                var remaining = chunk.count - 15
                while remaining >= 255 { block.append(255); remaining -= 255 }
                block.append(UInt8(remaining))
            }
            block.append(contentsOf: chunk)
            framed.append(Data("bv41".utf8))
            framed.append(le(UInt32(chunk.count)))
            framed.append(le(UInt32(block.count)))
            framed.append(block)
        }
        framed.append(Data("bv4$".utf8))
        return framed
    }

    private struct Attachment {
        let id: String
        let data: Data
        let pdf: Bool
    }

    private struct PageRecord {
        let id: String
        let notes: String
        let template: String
        let paper: Attachment
        let size: CGSize
        let content: Data
    }

    private final class Writer {
        let device = UInt64.random(in: 1...UInt64(Int64.max))
        let timestamp = Date().timeIntervalSince1970 * 1000
        var sequence = UInt64(Date().timeIntervalSince1970 * 1000)
        var element: UInt64 = 0

        func id() -> String { UUID().uuidString.uppercased() }
        func nonce() -> UInt64 { UInt64(UInt32.random(in: 0...UInt32.max)) }
        func clock(_ version: UInt64? = 1) -> Data {
            (version.map { v(1, $0) } ?? Data()) + v(2, nonce())
        }
        func register(_ value: Data) -> Data { value + b(2, clock()) }
        func stamp() -> Data { d(10, timestamp) + s(11, id()) }
        func pair(_ field: Int) -> Data {
            sequence += 1
            return v(field, device) + v(field + 1, sequence)
        }
        func trio(_ field: Int) -> Data { pair(field) + v(field + 2, 24) }
        func event(_ id: String, _ kind: Int, _ body: Data) -> Data { s(1, id) + b(kind, body) }
        func metadata(_ id: String, _ c: Data, attachment: String? = nil) -> Data {
            element += 1
            var body = s(1, id) + b(2, c)
            if let attachment { body += s(4, attachment) }
            body += v(8, device) + v(9, element) + v(14, 5381) + v(16, 24)
            return body
        }
        func inkRecords(_ ink: Ink, index: Int) throws -> [Data] {
            guard ink.rgba.count == 4, ink.rgba.allSatisfy({ $0.isFinite && (0...1).contains($0) })
            else { throw Failure.invalidObject }
            let e = id(), c = clock(2)
            var rgba = ink.rgba
            if ink.highlight { rgba[3] = 0.5 }
            var colour = Data()
            for (i, value) in rgba.enumerated() where value != 0 { colour += f(i + 1, value) }
            var body = s(1, e) + b(2, try strokeFrame(ink)) + b(4, colour)
            if ink.highlight { body += v(5, 1) }
            body += b(6, Data())
            body += b(7, b(1, v(1, UInt64(index)) + v(2, nonce())))
            body += b(9, Data()) + b(15, c) + b(20, Data()) + v(21, 24)
            return [metadata(e, c), b(7, body)]
        }
        func imageRecords(_ image: Picture, attachment: Attachment) throws -> [Data] {
            guard valid(image.rect), !image.png.isEmpty else { throw Failure.invalidObject }
            let e = id(), c = clock(2)
            let x = Double(image.rect.minX) * scale, y = Double(image.rect.minY) * scale
            let w = Double(image.rect.width) * scale, h = Double(image.rect.height) * scale
            var body = s(1, e) + b(2, rect(x, y, w, h))
            body += b(3, rect(x + w / 2, y + h / 2, w, h))
            body += s(4, attachment.id) + b(5, b(1, clock()))
            body += b(15, c) + v(18, 24)
            return [metadata(e, c, attachment: attachment.id), b(1, body)]
        }
        func textRecords(_ text: TextObject) throws -> [Data] {
            guard valid(text.rect), !text.rtf.isEmpty else { throw Failure.invalidObject }
            let e = id(), c = clock(nil), pad = 10.0
            let x = Double(text.rect.minX) * scale, y = Double(text.rect.minY) * scale
            let w = Double(text.rect.width) * scale, h = Double(text.rect.height) * scale
            var body = s(1, e) + b(2, rect(x - pad, y - pad, w + 2 * pad, h + 2 * pad))
            body += b(3, rect(x, y, w, h)) + b(4, f(1, 1) + f(4, 1))
            body += b(5, b(1, clock())) + b(6, text.rtf)
            let white = point(1, 1) + f(3, 1)
            body += b(7, white) + b(9, white) + f(10, pad)
            body += b(15, c) + b(18, f(2, 5)) + b(19, f(4, 0.2))
            body += s(20, ".tb-0") + b(21, Data()) + v(27, 24)
            return [metadata(e, c), b(8, body)]
        }
        func documentEvents(title: String, doc: String, pages: [PageRecord],
                            attachments: [Attachment]) -> [Data] {
            let constant = "5A53E89E-F4C2-4548-8DD3-E9DF9FB4592E"
            var first = s(1, doc) + b(2, register(s(1, title)))
            first += b(3, register(s(1, constant))) + b(6, register(s(1, "P")))
            first += b(7, register(s(1, constant))) + s(9, "auto") + stamp()
            first += pair(13) + b(17, Data()) + b(18, Data())
            first += b(19, b(2, clock())) + v(20, 24)
            var events = [event(doc, 30, first)]
            for a in attachments {
                var body = s(1, a.id) + s(2, a.id) + v(5, UInt64(a.data.count))
                body += s(6, doc) + stamp() + b(12, a.pdf ? v(1, 1) + v(2, 1) : Data())
                body += trio(14)
                events.append(event(a.id, 6, body))
                if let p = pages.first(where: { $0.paper.id == a.id }) {
                    var template = s(1, doc) + s(2, p.template) + s(4, a.id)
                    template += v(5, 1) + v(6, 1)
                    template += b(8, point(Double(p.size.width) * scale, Double(p.size.height) * scale))
                    template += s(9, p.template + "_Sidenotes_1_1 - White") + stamp()
                    template += b(12, b(2, clock())) + b(13, b(2, clock()))
                    template += pair(15) + b(17, register(v(1, 1)))
                    template += b(19, b(2, clock())) + v(21, 24)
                    events.append(event(p.template, 2, template))
                }
            }
            let colours = b(1, b(2, b(1, f(1, 0.8666667) + f(2, 0.8666667) + f(3, 0.8666667) + f(4, 1))
                + b(2, f(1, 1) + f(2, 1) + f(3, 1) + f(4, 1))))
            for (i, p) in pages.enumerated() {
                let key = String(i, radix: 36, uppercase: true)
                let order = "43" + String(repeating: "0", count: max(0, 4 - key.count)) + key
                var body = s(1, doc) + s(2, p.id) + b(3, register(s(1, p.template)))
                body += b(4, register(s(1, order))) + stamp() + trio(13)
                body += b(17, register(colours))
                events.append(event(p.id, 54, body))
            }
            for p in pages {
                let body = v(1, 1) + s(2, doc) + s(4, p.notes) + s(6, "auto") + stamp() + trio(13)
                events.append(event(p.notes, 105, body))
            }
            var current = s(1, doc) + s(2, pages[0].id) + s(3, "PagingViewServiceUpdater:" + id())
            current += stamp() + trio(13)
            events.append(event(doc, 10, current))
            for p in pages where !p.content.isEmpty {
                events.append(event(p.notes, 102, s(1, p.notes) + stamp() + trio(13) + s(16, doc)))
            }
            return events
        }
    }

    static func write(title: String, pages: [Page], thumbnail: Data, to url: URL) throws {
        guard !pages.isEmpty, !thumbnail.isEmpty, pages.count < 65_000 else { throw Failure.invalidPage }
        let writer = Writer()
        var records: [PageRecord] = [], papers: [Attachment] = [], pictures: [Attachment] = []
        for page in pages {
            guard valid(CGRect(origin: .zero, size: page.size)), !page.background.isEmpty else { throw Failure.invalidPage }
            let p = String(writer.id().dropLast()) + "4"
            let n = String(p.dropLast()) + "5"
            let paper = Attachment(id: writer.id(), data: page.background, pdf: true)
            papers.append(paper)
            var content: [Data] = []
            for picture in page.pictures {
                let a = Attachment(id: writer.id(), data: picture.png, pdf: false)
                pictures.append(a)
                content += try writer.imageRecords(picture, attachment: a)
            }
            for (index, ink) in page.ink.enumerated() {
                content += try writer.inkRecords(ink, index: index + 1)
            }
            for text in page.texts { content += try writer.textRecords(text) }
            records.append(PageRecord(id: p, notes: n, template: writer.id(), paper: paper,
                                      size: page.size, content: stream(content)))
        }
        let attachments = papers + pictures
        let doc = writer.id()
        var files: [(String, Data)] = [("index.search.pb", Data())]
        files.append(("index.notes.pb", stream(records.map { s(1, $0.notes) + s(2, "notes/" + $0.notes) })))
        for p in records { files.append(("notes/" + p.notes, p.content)) }
        files.append(("index.events.pb", stream(writer.documentEvents(title: title, doc: doc, pages: records, attachments: attachments))))
        files.append(("thumbnail.jpg", thumbnail))
        files.append(("index.attachments.pb", stream(attachments.map { s(1, $0.id) + s(2, "attachments/" + $0.id) })))
        for a in attachments { files.append(("attachments/" + a.id, a.data)) }
        files.append(("schema.pb", v(1, 24)))
        try zip(files, to: url)
    }

    // ZIP32 stored entries, CRC32, central directory, no ZIP64. Fail before truncation.
    private static let crcTable: [UInt32] = (0..<256).map { value in
        var n = UInt32(value)
        for _ in 0..<8 { n = (n & 1 != 0) ? (n >> 1) ^ 0xEDB88320 : n >> 1 }
        return n
    }

    private static func crc(_ data: Data) -> UInt32 {
        var n: UInt32 = 0xFFFFFFFF
        for byte in data { n = crcTable[Int((n ^ UInt32(byte)) & 255)] ^ (n >> 8) }
        return n ^ 0xFFFFFFFF
    }

    private static func zip(_ files: [(String, Data)], to url: URL) throws {
        guard files.count <= Int(UInt16.max) else { throw Failure.tooLarge }
        let temporary = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        let handle = try FileHandle(forWritingTo: temporary)
        defer { try? handle.close() }
        var offset: UInt64 = 0
        var directory = Data()
        func u16(_ n: UInt16) -> Data { le(n) }
        func u32(_ n: UInt32) -> Data { le(n) }
        for (name, data) in files {
            let filename = Data(name.utf8)
            guard filename.count <= Int(UInt16.max), data.count < Int(UInt32.max),
                  offset + UInt64(data.count) + UInt64(filename.count) + 30 < UInt64(UInt32.max)
            else { throw Failure.tooLarge }
            let size = UInt32(data.count), checksum = crc(data), length = UInt16(filename.count)
            var local = u32(0x04034b50) + u16(20) + u16(0x0800) + u16(0)
            local += u16(0) + u16(33) + u32(checksum) + u32(size) + u32(size)
            local += u16(length) + u16(0) + filename
            try handle.write(contentsOf: local)
            try handle.write(contentsOf: data)
            var central = u32(0x02014b50) + u16(20) + u16(20) + u16(0x0800) + u16(0)
            central += u16(0) + u16(33) + u32(checksum) + u32(size) + u32(size)
            central += u16(length) + u16(0) + u16(0) + u16(0) + u16(0)
            central += u32(0) + u32(UInt32(offset)) + filename
            directory += central
            offset += UInt64(local.count + data.count)
        }
        guard offset + UInt64(directory.count) + 22 < UInt64(UInt32.max) else { throw Failure.tooLarge }
        try handle.write(contentsOf: directory)
        let count = UInt16(files.count)
        var end = u32(0x06054b50) + u16(0) + u16(0) + u16(count) + u16(count)
        end += u32(UInt32(directory.count)) + u32(UInt32(offset)) + u16(0)
        try handle.write(contentsOf: end)
        try handle.close()
        try FileManager.default.moveItem(at: temporary, to: url)
    }
}

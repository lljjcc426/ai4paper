import PDFKit

/// A vector illustration can contain ordinary, selectable PDF text. Track the
/// placement of each Form XObject before PDFKit flattens its labels into lines.
final class PDFArtwork {
    private var transform = CGAffineTransform.identity
    private var stack = [CGAffineTransform]()
    private(set) var panels = [CGRect]()
    private var hasPanelMask = false

    init(_ page: PDFPage) {
        guard let ref = page.pageRef, page.rotation == 0, let ops = CGPDFOperatorTableCreate() else { return }
        let stream = CGPDFContentStreamCreateWithPage(ref)
        CGPDFOperatorTableSetCallback(ops, "q") { _, info in
            let state = Unmanaged<PDFArtwork>.fromOpaque(info!).takeUnretainedValue()
            state.stack.append(state.transform)
        }
        CGPDFOperatorTableSetCallback(ops, "Q") { _, info in
            let state = Unmanaged<PDFArtwork>.fromOpaque(info!).takeUnretainedValue()
            if let previous = state.stack.popLast() { state.transform = previous }
        }
        CGPDFOperatorTableSetCallback(ops, "cm") { scanner, info in
            let state = Unmanaged<PDFArtwork>.fromOpaque(info!).takeUnretainedValue()
            var m = CGAffineTransform.identity
            guard CGPDFScannerPopNumber(scanner, &m.ty), CGPDFScannerPopNumber(scanner, &m.tx),
                  CGPDFScannerPopNumber(scanner, &m.d), CGPDFScannerPopNumber(scanner, &m.c),
                  CGPDFScannerPopNumber(scanner, &m.b), CGPDFScannerPopNumber(scanner, &m.a) else { return }
            state.transform = m.concatenating(state.transform)
        }
        CGPDFOperatorTableSetCallback(ops, "Do") { scanner, info in
            Unmanaged<PDFArtwork>.fromOpaque(info!).takeUnretainedValue().place(scanner)
        }
        let scanner = CGPDFScannerCreate(stream, ops, Unmanaged.passUnretained(self).toOpaque())
        CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
        CGPDFOperatorTableRelease(ops)
        CGPDFContentStreamRelease(stream)
    }

    private static func box(_ dict: CGPDFDictionaryRef) -> CGRect? {
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dict, "BBox", &array), let array else { return nil }
        var x: CGFloat = 0, y: CGFloat = 0, x1: CGFloat = 0, y1: CGFloat = 0
        guard CGPDFArrayGetNumber(array, 0, &x), CGPDFArrayGetNumber(array, 1, &y),
              CGPDFArrayGetNumber(array, 2, &x1), CGPDFArrayGetNumber(array, 3, &y1) else { return nil }
        return CGRect(x: x, y: y, width: x1-x, height: y1-y)
    }

    private func place(_ scanner: CGPDFScannerRef) {
        var name: UnsafePointer<CChar>?, stream: CGPDFStreamRef?
        guard CGPDFScannerPopName(scanner, &name), let name,
              let object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "XObject", name),
              CGPDFObjectGetValue(object, .stream, &stream), let stream,
              let dict = CGPDFStreamGetDictionary(stream), let box = Self.box(dict) else { return }
        var matrix: CGPDFArrayRef?
        var m = CGAffineTransform.identity
        if CGPDFDictionaryGetArray(dict, "Matrix", &matrix), let matrix {
            CGPDFArrayGetNumber(matrix, 0, &m.a)
            CGPDFArrayGetNumber(matrix, 1, &m.b)
            CGPDFArrayGetNumber(matrix, 2, &m.c)
            CGPDFArrayGetNumber(matrix, 3, &m.d)
            CGPDFArrayGetNumber(matrix, 4, &m.tx)
            CGPDFArrayGetNumber(matrix, 5, &m.ty)
        }
        let region = box.applying(m.concatenating(transform))
        panels.append(region)
        if Self.alphaGroups(dict).contains(where: { CGPDFStreamGetDictionary($0).flatMap(Self.box) == box }) {
            hasPanelMask = true
        }
    }

    private static func alphaGroups(_ dict: CGPDFDictionaryRef) -> [CGPDFStreamRef] {
        var resources: CGPDFDictionaryRef?, states: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(dict, "Resources", &resources), let resources,
              CGPDFDictionaryGetDictionary(resources, "ExtGState", &states), let states else { return [] }
        var groups = [CGPDFStreamRef]()
        CGPDFDictionaryApplyBlock(states, { _, obj, _ in
            var state: CGPDFDictionaryRef?, mask: CGPDFDictionaryRef?, type: UnsafePointer<CChar>?, group: CGPDFStreamRef?
            if CGPDFObjectGetValue(obj, .dictionary, &state), let state,
               CGPDFDictionaryGetDictionary(state, "SMask", &mask), let mask,
               CGPDFDictionaryGetName(mask, "S", &type), let type, String(cString: type) == "Alpha",
               CGPDFDictionaryGetStream(mask, "G", &group), let group { groups.append(group) }
            return true
        }, nil)
        return groups
    }

    // Quartz can misplace a nested soft mask and erase the entire panel. Work
    // only on Quartz's single-page copy, and only for a solid, full-panel fill.
    private func renderingCopy(_ page: PDFPage) -> PDFDocument? {
        guard hasPanelMask, var data = page.dataRepresentation,
              let provider = CGDataProvider(data: data as CFData), let copy = CGPDFDocument(provider),
              let dict = copy.page(at: 1)?.dictionary else { return nil }
        let groups = Self.alphaGroups(dict)
        var format = CGPDFDataFormat.raw
        guard groups.count == 1, let group = groups.first,
              let groupDict = CGPDFStreamGetDictionary(group), let box = Self.box(groupDict),
              let bytes = CGPDFStreamCopyData(group, &format) else { return nil }
        let tokens = String(decoding: bytes as Data, as: UTF8.self).split(whereSeparator: \.isWhitespace)
            .filter { $0 != "q" && $0 != "Q" }
        guard tokens.count == 6, tokens[4] == "re", tokens[5] == "f",
              tokens.prefix(4).compactMap({ Double($0) }) == [box.minX, box.minY, box.width, box.height].map(Double.init)
        else { return nil }
        // Replace the one inline mask in the Quartz copy with the PDF default,
        // padding to preserve all cross-reference offsets. Leave image masks alone.
        let key = Data("/SMask << /G ".utf8)
        guard let match = data.range(of: key),
              data.range(of: key, in: match.upperBound..<data.endIndex) == nil,
              let end = data.range(of: Data(" /S /Alpha >>".utf8), in: match.upperBound..<data.endIndex),
              String(decoding: data[match.upperBound..<end.lowerBound], as: UTF8.self).contains(#/^\d+ 0 R$/#)
        else { return nil }
        let range = match.lowerBound..<end.upperBound
        data.replaceSubrange(range, with: "/SMask /None".padding(toLength: range.count, withPad: " ", startingAt: 0).utf8)
        return PDFDocument(data: data)
    }

    func draw(_ page: PDFPage, to context: CGContext) {
        if let copy = renderingCopy(page), let rendered = copy.page(at: 0) {
            rendered.draw(with: .cropBox, to: context)
        } else {
            page.draw(with: .cropBox, to: context)
        }
    }
}

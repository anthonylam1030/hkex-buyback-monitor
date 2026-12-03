import Foundation

enum BIFF8Error: LocalizedError {
    case emptyWorkbook
    case worksheetNotFound

    var errorDescription: String? {
        switch self {
        case .emptyWorkbook: return "港交所 Excel 工作簿為空。"
        case .worksheetNotFound: return "無法定位港交所回購工作表。"
        }
    }
}

/// Pure Swift BIFF8 (.xls) parser supporting SST (including CONTINUE records across string boundaries),
/// LABELSST, LABEL, RSTRING, NUMBER, RK, MULRK, and STRING formula results.
struct BIFF8XLSParser {
    private static let recBOF: UInt16 = 0x0809
    private static let recEOF: UInt16 = 0x000A
    private static let recContinue: UInt16 = 0x003C
    private static let recBoundSheet: UInt16 = 0x0085
    private static let recSST: UInt16 = 0x00FC
    private static let recLabelSST: UInt16 = 0x00FD
    private static let recLabel: UInt16 = 0x0204
    private static let recRString: UInt16 = 0x00D6
    private static let recNumber: UInt16 = 0x0203
    private static let recRK: UInt16 = 0x027E
    private static let recMulRK: UInt16 = 0x00BD
    private static let recFormula: UInt16 = 0x0006
    private static let recString: UInt16 = 0x0207

    static func parseFirstSheet(xlsData: Data) throws -> [[String?]] {
        let reader = try OLE2Reader(data: xlsData)
        let stream = try reader.readStream(named: ["Workbook", "Book"])
        guard stream.count >= 4 else { throw BIFF8Error.emptyWorkbook }

        var sst: [String] = []
        var firstSheetOffset: Int?

        // Pass 1: Read workbook globals (up to first EOF) to collect SST and BOUNDSHEET offsets
        var pos = 0
        while pos + 4 <= stream.count {
            let recId = readUInt16(stream, pos)
            let recLen = Int(readUInt16(stream, pos + 2))
            let payloadStart = pos + 4
            let payloadEnd = min(payloadStart + recLen, stream.count)
            pos = payloadEnd

            if recId == recBoundSheet && firstSheetOffset == nil && payloadEnd - payloadStart >= 8 {
                let bofOffset = Int(readUInt32(stream, payloadStart))
                let sheetType = stream[payloadStart + 5]
                if sheetType == 0x00 { // Worksheet
                    firstSheetOffset = bofOffset
                }
            } else if recId == recSST {
                // Collect SST + any immediately following CONTINUE records
                var chunks: [Data] = [stream.subdata(in: payloadStart..<payloadEnd)]
                while pos + 4 <= stream.count && readUInt16(stream, pos) == recContinue {
                    let cLen = Int(readUInt16(stream, pos + 2))
                    let cStart = pos + 4
                    let cEnd = min(cStart + cLen, stream.count)
                    chunks.append(stream.subdata(in: cStart..<cEnd))
                    pos = cEnd
                }
                sst = parseSST(chunks: chunks)
            } else if recId == recEOF {
                break
            }
        }

        guard let sheetStart = firstSheetOffset, sheetStart < stream.count else {
            throw BIFF8Error.worksheetNotFound
        }

        // Pass 2: Parse first worksheet records into a sparse grid
        var cells: [Int: [Int: String]] = [:]
        var maxRow = -1
        var maxCol = -1
        var pendingFormulaPos: (row: Int, col: Int)?

        pos = sheetStart
        var bofDepth = 0
        while pos + 4 <= stream.count {
            let recId = readUInt16(stream, pos)
            let recLen = Int(readUInt16(stream, pos + 2))
            let pStart = pos + 4
            let pEnd = min(pStart + recLen, stream.count)
            pos = pEnd

            if recId == recBOF {
                bofDepth += 1
                continue
            }
            if recId == recEOF {
                bofDepth -= 1
                if bofDepth <= 0 { break }
                continue
            }
            if bofDepth != 1 { continue }

            switch recId {
            case recLabelSST where pEnd - pStart >= 10:
                let row = Int(readUInt16(stream, pStart))
                let col = Int(readUInt16(stream, pStart + 2))
                let sstIdx = Int(readUInt32(stream, pStart + 6))
                if sstIdx >= 0 && sstIdx < sst.count {
                    setCell(&cells, row: row, col: col, value: sst[sstIdx], maxRow: &maxRow, maxCol: &maxCol)
                }

            case recLabel, recRString:
                if pEnd - pStart >= 9 {
                    let row = Int(readUInt16(stream, pStart))
                    let col = Int(readUInt16(stream, pStart + 2))
                    let text = parseInlineUnicodeString(stream, start: pStart + 6, end: pEnd)
                    setCell(&cells, row: row, col: col, value: text, maxRow: &maxRow, maxCol: &maxCol)
                }

            case recNumber where pEnd - pStart >= 14:
                let row = Int(readUInt16(stream, pStart))
                let col = Int(readUInt16(stream, pStart + 2))
                let val = readDouble(stream, pStart + 6)
                setCell(&cells, row: row, col: col, value: formatNumericCell(val), maxRow: &maxRow, maxCol: &maxCol)

            case recRK where pEnd - pStart >= 10:
                let row = Int(readUInt16(stream, pStart))
                let col = Int(readUInt16(stream, pStart + 2))
                let val = decodeRK(readUInt32(stream, pStart + 6))
                setCell(&cells, row: row, col: col, value: formatNumericCell(val), maxRow: &maxRow, maxCol: &maxCol)

            case recMulRK where pEnd - pStart >= 6:
                let row = Int(readUInt16(stream, pStart))
                let firstCol = Int(readUInt16(stream, pStart + 2))
                let lastCol = Int(readUInt16(stream, pEnd - 2))
                var cur = pStart + 4
                for col in firstCol...lastCol where cur + 6 <= pEnd - 2 {
                    let rkVal = decodeRK(readUInt32(stream, cur + 2))
                    setCell(&cells, row: row, col: col, value: formatNumericCell(rkVal), maxRow: &maxRow, maxCol: &maxCol)
                    cur += 6
                }

            case recFormula where pEnd - pStart >= 14:
                let row = Int(readUInt16(stream, pStart))
                let col = Int(readUInt16(stream, pStart + 2))
                // If bytes 12..13 == 0xFFFF and byte 6 == 0x00, string result follows in STRING record
                if stream[pStart + 12] == 0xFF && stream[pStart + 13] == 0xFF && stream[pStart + 6] == 0x00 {
                    pendingFormulaPos = (row, col)
                } else if !(stream[pStart + 12] == 0xFF && stream[pStart + 13] == 0xFF) {
                    let val = readDouble(stream, pStart + 6)
                    setCell(&cells, row: row, col: col, value: formatNumericCell(val), maxRow: &maxRow, maxCol: &maxCol)
                }

            case recString:
                if let target = pendingFormulaPos, pEnd - pStart >= 3 {
                    let text = parseInlineUnicodeString(stream, start: pStart, end: pEnd)
                    setCell(&cells, row: target.row, col: target.col, value: text, maxRow: &maxRow, maxCol: &maxCol)
                    pendingFormulaPos = nil
                }

            default:
                pendingFormulaPos = nil
            }
        }

        guard maxRow >= 0 && maxCol >= 0 else { return [] }
        var grid: [[String?]] = []
        grid.reserveCapacity(maxRow + 1)
        for r in 0...maxRow {
            var rowArr = [String?](repeating: nil, count: maxCol + 1)
            if let rowMap = cells[r] {
                for (c, val) in rowMap {
                    rowArr[c] = val.isEmpty ? nil : val
                }
            }
            grid.append(rowArr)
        }
        return grid
    }

    private static func setCell(
        _ cells: inout [Int: [Int: String]],
        row: Int,
        col: Int,
        value: String,
        maxRow: inout Int,
        maxCol: inout Int
    ) {
        cells[row, default: [:]][col] = value
        if row > maxRow { maxRow = row }
        if col > maxCol { maxCol = col }
    }

    /// Parse BIFF8 Shared String Table across SST + CONTINUE chunks (handling mid-string compression switches).
    private static func parseSST(chunks: [Data]) -> [String] {
        guard !chunks.isEmpty, chunks[0].count >= 8 else { return [] }
        let uniqueCount = Int(readUInt32(chunks[0], 4))
        var result: [String] = []
        result.reserveCapacity(uniqueCount)

        var chunkIdx = 0
        var offset = 8

        func ensureBytes(_ count: Int) -> Bool {
            while chunkIdx < chunks.count && offset >= chunks[chunkIdx].count {
                chunkIdx += 1
                offset = 0
            }
            return chunkIdx < chunks.count && offset + count <= chunks[chunkIdx].count
        }

        func readByte() -> UInt8? {
            guard ensureBytes(1) else { return nil }
            let b = chunks[chunkIdx][offset]
            offset += 1
            return b
        }

        func readU16() -> UInt16? {
            guard let lo = readByte(), let hi = readByte() else { return nil }
            return UInt16(lo) | (UInt16(hi) << 8)
        }

        func readU32() -> UInt32? {
            guard let b0 = readByte(), let b1 = readByte(), let b2 = readByte(), let b3 = readByte() else { return nil }
            return UInt32(b0) | (UInt32(b1) << 8) | (UInt32(b2) << 16) | (UInt32(b3) << 24)
        }

        func skipBytes(_ count: Int) {
            var remaining = count
            while remaining > 0 && chunkIdx < chunks.count {
                let avail = chunks[chunkIdx].count - offset
                if avail <= 0 {
                    chunkIdx += 1
                    offset = 0
                    continue
                }
                let take = min(avail, remaining)
                offset += take
                remaining -= take
            }
        }

        for _ in 0..<uniqueCount {
            guard let charCountU16 = readU16(), let flags = readByte() else { break }
            var remainingChars = Int(charCountU16)
            var isUTF16 = (flags & 0x01) != 0
            let hasExt = (flags & 0x04) != 0
            let hasRich = (flags & 0x08) != 0

            var richRuns = 0
            if hasRich {
                richRuns = Int(readU16() ?? 0)
            }
            var extSize = 0
            if hasExt {
                extSize = Int(readU32() ?? 0)
            }

            var str = ""
            while remainingChars > 0 && chunkIdx < chunks.count {
                if offset >= chunks[chunkIdx].count {
                    chunkIdx += 1
                    offset = 0
                    if chunkIdx >= chunks.count { break }
                    // First byte of a CONTINUE chunk splitting a string is the new compression flag
                    let contFlag = chunks[chunkIdx][offset]
                    offset += 1
                    isUTF16 = (contFlag & 0x01) != 0
                }
                let availBytes = chunks[chunkIdx].count - offset
                if isUTF16 {
                    let charsHere = min(remainingChars, availBytes / 2)
                    if charsHere > 0 {
                        let sub = chunks[chunkIdx].subdata(in: offset..<(offset + charsHere * 2))
                        str += String(data: sub, encoding: .utf16LittleEndian) ?? ""
                        offset += charsHere * 2
                        remainingChars -= charsHere
                    } else {
                        break
                    }
                } else {
                    let charsHere = min(remainingChars, availBytes)
                    if charsHere > 0 {
                        let sub = chunks[chunkIdx].subdata(in: offset..<(offset + charsHere))
                        str += String(data: sub, encoding: .isoLatin1) ?? ""
                        offset += charsHere
                        remainingChars -= charsHere
                    } else {
                        break
                    }
                }
            }

            if richRuns > 0 { skipBytes(richRuns * 4) }
            if extSize > 0 { skipBytes(extSize) }
            result.append(str)
        }
        return result
    }

    private static func parseInlineUnicodeString(_ data: Data, start: Int, end: Int) -> String {
        guard start + 3 <= end else { return "" }
        let charCount = Int(readUInt16(data, start))
        let flags = data[start + 2]
        let isUTF16 = (flags & 0x01) != 0
        let textStart = start + 3
        if isUTF16 {
            let byteLen = min(charCount * 2, max(0, end - textStart))
            return String(data: data.subdata(in: textStart..<(textStart + byteLen)), encoding: .utf16LittleEndian) ?? ""
        } else {
            let byteLen = min(charCount, max(0, end - textStart))
            return String(data: data.subdata(in: textStart..<(textStart + byteLen)), encoding: .isoLatin1) ?? ""
        }
    }

    private static func decodeRK(_ rk: UInt32) -> Double {
        var value: Double
        if (rk & 0x02) != 0 {
            let signed = Int32(bitPattern: rk) >> 2
            value = Double(signed)
        } else {
            let bits = UInt64(rk & 0xFFFFFFFC) << 32
            value = Double(bitPattern: bits)
        }
        if (rk & 0x01) != 0 {
            value /= 100.0
        }
        return value
    }

    private static func formatNumericCell(_ val: Double) -> String {
        if val.rounded() == val && abs(val) < 1e15 {
            return String(Int64(val.rounded()))
        }
        return String(val)
    }

    private static func readUInt16(_ data: Data, _ offset: Int) -> UInt16 {
        guard offset + 2 <= data.count else { return 0 }
        return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32(_ data: Data, _ offset: Int) -> UInt32 {
        guard offset + 4 <= data.count else { return 0 }
        return UInt32(data[offset]) |
            (UInt32(data[offset + 1]) << 8) |
            (UInt32(data[offset + 2]) << 16) |
            (UInt32(data[offset + 3]) << 24)
    }

    private static func readDouble(_ data: Data, _ offset: Int) -> Double {
        guard offset + 8 <= data.count else { return 0 }
        var bits: UInt64 = 0
        for i in 0..<8 {
            bits |= UInt64(data[offset + i]) << (i * 8)
        }
        return Double(bitPattern: bits)
    }
}

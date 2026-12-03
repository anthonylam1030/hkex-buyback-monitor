import Foundation

enum OLE2Error: LocalizedError {
    case invalidHeader
    case streamNotFound(String)
    case corruptedFile

    var errorDescription: String? {
        switch self {
        case .invalidHeader: return "檔案並非有效的港交所官方 .xls（OLE2）格式。"
        case .streamNotFound(let name): return "找不到 Excel 工作簿資料流（\(name)）。"
        case .corruptedFile: return "港交所 .xls 檔案結構損毀或不完整。"
        }
    }
}

/// Pure Swift reader for OLE2 / Compound File Binary (CFB) format used by legacy .xls files.
struct OLE2Reader {
    private static let magic: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]
    private static let endOfChain: UInt32 = 0xFFFFFFFE
    private static let freeSect: UInt32 = 0xFFFFFFFF

    private let data: Data
    private let sectorSize: Int
    private let miniSectorSize: Int
    private let miniStreamCutoff: Int
    private let fat: [UInt32]
    private let firstDirSector: UInt32
    private let firstMiniFatSector: UInt32
    private let numMiniFatSectors: Int

    init(data: Data) throws {
        guard data.count >= 512 else { throw OLE2Error.invalidHeader }
        for i in 0..<8 where data[i] != Self.magic[i] {
            throw OLE2Error.invalidHeader
        }
        self.data = data

        let sectorShift = Int(Self.readUInt16(data, offset: 30))
        let miniSectorShift = Int(Self.readUInt16(data, offset: 32))
        guard sectorShift >= 7 && sectorShift <= 16 else { throw OLE2Error.corruptedFile }
        self.sectorSize = 1 << sectorShift
        self.miniSectorSize = 1 << miniSectorShift
        self.firstDirSector = Self.readUInt32(data, offset: 48)
        self.miniStreamCutoff = Int(Self.readUInt32(data, offset: 56))
        self.firstMiniFatSector = Self.readUInt32(data, offset: 60)
        self.numMiniFatSectors = Int(Self.readUInt32(data, offset: 64))
        let firstDifatSector = Self.readUInt32(data, offset: 68)
        let numDifatSectors = Int(Self.readUInt32(data, offset: 72))

        // Build DIFAT (list of FAT sector indices)
        var fatSectors: [UInt32] = []
        for i in 0..<109 {
            let s = Self.readUInt32(data, offset: 76 + i * 4)
            if s != Self.freeSect && s != Self.endOfChain {
                fatSectors.append(s)
            }
        }
        var curDifat = firstDifatSector
        var difatVisited = 0
        while curDifat != Self.endOfChain && curDifat != Self.freeSect && difatVisited < numDifatSectors {
            let base = (Int(curDifat) + 1) * sectorSize
            guard base + sectorSize <= data.count else { break }
            let entriesPerSector = (sectorSize / 4) - 1
            for i in 0..<entriesPerSector {
                let s = Self.readUInt32(data, offset: base + i * 4)
                if s != Self.freeSect && s != Self.endOfChain {
                    fatSectors.append(s)
                }
            }
            curDifat = Self.readUInt32(data, offset: base + entriesPerSector * 4)
            difatVisited += 1
        }

        // Read FAT table
        var fatEntries: [UInt32] = []
        fatEntries.reserveCapacity(fatSectors.count * (sectorSize / 4))
        for s in fatSectors {
            let base = (Int(s) + 1) * sectorSize
            guard base + sectorSize <= data.count else { continue }
            for i in stride(from: 0, to: sectorSize, by: 4) {
                fatEntries.append(Self.readUInt32(data, offset: base + i))
            }
        }
        self.fat = fatEntries
    }

    func readStream(named targetNames: [String]) throws -> Data {
        let dirData = try readChain(startSector: firstDirSector)
        let lowerTargets = Set(targetNames.map { $0.lowercased() })

        var rootStartSector: UInt32 = Self.endOfChain
        var rootSize = 0
        var matchedEntry: (startSector: UInt32, size: Int)?

        var offset = 0
        while offset + 128 <= dirData.count {
            let nameLen = Int(Self.readUInt16(dirData, offset: offset + 64))
            let objType = dirData[offset + 66]
            let startSector = Self.readUInt32(dirData, offset: offset + 116)
            let streamSize = Int(Self.readUInt32(dirData, offset: offset + 120))

            if objType == 5 { // Root Entry
                rootStartSector = startSector
                rootSize = streamSize
            } else if objType == 2 && nameLen >= 2 { // Stream
                let byteLen = min(nameLen - 2, 64)
                let nameData = dirData.subdata(in: offset..<(offset + byteLen))
                if let name = String(data: nameData, encoding: .utf16LittleEndian),
                   lowerTargets.contains(name.lowercased()) {
                    matchedEntry = (startSector, streamSize)
                }
            }
            offset += 128
        }

        guard let entry = matchedEntry else {
            throw OLE2Error.streamNotFound(targetNames.joined(separator: "/"))
        }

        if entry.size < miniStreamCutoff && rootStartSector != Self.endOfChain {
            return try readMiniStream(
                startMiniSector: entry.startSector,
                size: entry.size,
                rootStartSector: rootStartSector,
                rootSize: rootSize
            )
        } else {
            var full = try readChain(startSector: entry.startSector)
            if full.count > entry.size {
                full = full.prefix(entry.size)
            }
            return full
        }
    }

    private func readChain(startSector: UInt32) throws -> Data {
        var out = Data()
        var sector = startSector
        var visited = 0
        let maxSteps = max(fat.count, 1) + 4
        while sector != Self.endOfChain && sector != Self.freeSect && visited < maxSteps {
            let base = (Int(sector) + 1) * sectorSize
            guard base >= 0 && base < data.count else { break }
            let end = min(base + sectorSize, data.count)
            out.append(data[base..<end])
            let idx = Int(sector)
            guard idx >= 0 && idx < fat.count else { break }
            sector = fat[idx]
            visited += 1
        }
        return out
    }

    private func readMiniStream(
        startMiniSector: UInt32,
        size: Int,
        rootStartSector: UInt32,
        rootSize: Int
    ) throws -> Data {
        let rootContainer = try readChain(startSector: rootStartSector).prefix(rootSize)
        let miniFatRaw = try readChain(startSector: firstMiniFatSector)
        var miniFat: [UInt32] = []
        for i in stride(from: 0, to: miniFatRaw.count - 3, by: 4) {
            miniFat.append(Self.readUInt32(miniFatRaw, offset: i))
        }

        var out = Data()
        var ms = startMiniSector
        var steps = 0
        while ms != Self.endOfChain && ms != Self.freeSect && out.count < size && steps < miniFat.count + 4 {
            let base = Int(ms) * miniSectorSize
            guard base >= 0 && base < rootContainer.count else { break }
            let end = min(base + miniSectorSize, rootContainer.count)
            out.append(rootContainer[base..<end])
            let idx = Int(ms)
            guard idx >= 0 && idx < miniFat.count else { break }
            ms = miniFat[idx]
            steps += 1
        }
        return Data(out.prefix(size))
    }

    static func readUInt16(_ data: Data, offset: Int) -> UInt16 {
        guard offset + 2 <= data.count else { return 0 }
        return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    static func readUInt32(_ data: Data, offset: Int) -> UInt32 {
        guard offset + 4 <= data.count else { return 0 }
        return UInt32(data[offset]) |
            (UInt32(data[offset + 1]) << 8) |
            (UInt32(data[offset + 2]) << 16) |
            (UInt32(data[offset + 3]) << 24)
    }
}

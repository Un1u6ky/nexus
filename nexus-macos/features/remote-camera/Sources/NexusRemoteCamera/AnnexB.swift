import Foundation

public enum AnnexB {
    public static func units(_ data: Data) -> [Data] {
        let bytes = [UInt8](data)
        var marks: [(code: Int, payload: Int)] = []
        var index = 0
        while index + 2 < bytes.count {
            if index + 3 < bytes.count, bytes[index] == 0, bytes[index + 1] == 0, bytes[index + 2] == 0, bytes[index + 3] == 1 {
                marks.append((index, index + 4))
                index += 4
            } else if bytes[index] == 0, bytes[index + 1] == 0, bytes[index + 2] == 1 {
                marks.append((index, index + 3))
                index += 3
            } else {
                index += 1
            }
        }
        var nals: [Data] = []
        for (offset, mark) in marks.enumerated() {
            let end = offset + 1 < marks.count ? marks[offset + 1].code : bytes.count
            if end > mark.payload {
                nals.append(Data(bytes[mark.payload..<end]))
            }
        }
        return nals
    }

    public static func kind(_ nal: Data) -> UInt8 {
        nal.first.map { $0 & 0x1f } ?? 0
    }
}

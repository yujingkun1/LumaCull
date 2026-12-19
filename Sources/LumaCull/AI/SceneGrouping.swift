import Accelerate
import Foundation
import Vision

/// A small, explicitly versioned disk record. Stored as a spatial colour grid,
/// a difference hash and (when available) a quantized Vision revision 2 embedding.
struct ScenePrint {
    private static let header = 1 + 8 + 216
    let edges: UInt64
    let colors: [UInt8]
    let features: [Float]?

    static func make(_ sample: PixelSample, feature: VNFeaturePrintObservation?) -> Data {
        var data = Data([1])
        withUnsafeBytes(of: sample.edgeHash.littleEndian) { data.append(contentsOf: $0) }
        data.append(contentsOf: sample.colors)
        if let feature, feature.elementType == .float, feature.elementCount == 768,
           let vector = FaceEncoder.normalized(feature.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }) {
            data.append(contentsOf: vector.map { UInt8(clamping: Int(($0 * 512).rounded()) + 128) })
        }
        return data
    }

    init?(_ data: Data) {
        guard data.first == 1, data.count == Self.header || data.count == Self.header + 768 else { return nil }
        edges = data.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: 1, as: UInt64.self)) }
        colors = Array(data.dropFirst(9).prefix(216))
        features = FaceEncoder.normalized(data.dropFirst(Self.header).map { Float($0) - 128 })
    }

    /// Lower is closer. Reject on cheap tests first and never rely on semantic similarity alone.
    func difference(from other: ScenePrint, nearby: Bool) -> Float? {
        let hamming = (edges ^ other.edges).nonzeroBitCount
        guard hamming <= (nearby ? 27 : 20) else { return nil }
        var error = 0
        for i in colors.indices {
            let delta = Int(colors[i]) - Int(other.colors[i])
            error += delta * delta
        }
        let color = sqrt(Float(error) / 216.0) / 255
        guard color <= (nearby ? 0.18 : 0.12) else { return nil }
        guard let features, let otherFeatures = other.features else {
            return hamming <= 7 && color < 0.045 ? color + Float(hamming) / 128.0 : nil
        }
        let cosine = min(1, vDSP.dot(features, otherFeatures))
        let difference = (1 - cosine) + color * 0.6 + Float(hamming) / 320
        if cosine > 0.985 && color < 0.085 { return difference }
        guard cosine >= (nearby ? 0.82 : 0.92), difference < (nearby ? 0.254 : 0.158) else { return nil }
        return difference
    }
}

extension LocalVision {
    /// Compare against recent scenes and a bounded hash-band index, never an N² scan.
    /// The initial shot remains the anchor so a panning sequence cannot drift indefinitely.
    static func groups(_ items: [(String, Analysis, Date)]) -> [SimilarGroup] {
        struct Anchor {
            let print: ScenePrint
            let time: Date
            var shots: [(String, Int)]
        }
        var anchors = [Anchor]()
        var exact = [Data: Int]()
        var bands = [Int: [Int]]()
        var seen = Set<String>()
        for (id, item, date) in items.sorted(by: byTime) {
            if Task.isCancelled { return [] }
            guard seen.insert(id).inserted, !item.descriptor.isEmpty else { continue }
            if let match = exact[item.descriptor] {
                anchors[match].shots.append((id, item.score))
                continue
            }
            guard let print = ScenePrint(item.descriptor) else { continue }
            let keys = (0..<8).map { $0 * 256 + Int((print.edges >> ($0 * 8)) & 255) }
            var candidates = Set(max(0, anchors.count - 16)..<anchors.count)
            for key in keys {
                if let band = bands[key] { candidates.formUnion(band) }
            }
            var best = Float.infinity, match: Int?
            for index in candidates {
                let anchor = anchors[index]
                let nearby = date.timeIntervalSince(anchor.time) <= 90
                if let d = print.difference(from: anchor.print, nearby: nearby),
                   d < best || (d == best && index < (match ?? .max)) {
                    best = d
                    match = index
                }
            }
            if let match {
                anchors[match].shots.append((id, item.score))
                exact[item.descriptor] = match
            } else {
                let next = anchors.count
                for key in keys {
                    if (bands[key]?.count ?? 0) == 12 { bands[key]?.removeFirst() }
                    bands[key, default: []].append(next)
                }
                exact[item.descriptor] = next
                anchors.append(Anchor(print: print, time: date, shots: [(id, item.score)]))
            }
        }
        return anchors.compactMap { anchor in
            guard anchor.shots.count > 1 else { return nil }
            // Swift's stable sort preserves capture order for equal scores.
            return SimilarGroup(ids: anchor.shots.sorted { $0.1 > $1.1 }.map(\.0))
        }
    }

    static func byTime(_ lhs: (String, Analysis, Date), _ rhs: (String, Analysis, Date)) -> Bool {
        lhs.2 == rhs.2 ? lhs.0 < rhs.0 : lhs.2 < rhs.2
    }
}

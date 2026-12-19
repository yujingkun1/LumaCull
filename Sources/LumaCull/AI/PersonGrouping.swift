import Accelerate
import CoreGraphics
import Foundation

extension LocalVision {
    /// One anonymous centroid per person. Large, clear faces lead a group shot.
    /// The earliest matching face is its stable key, independent of the best cover.
    static func people(_ items: [(String, Analysis, Date)]) -> [PersonCluster] {
        var known = FaceIndex(), fallback = FaceIndex()
        var seen = Set<String>()
        for (id, item, _) in items.sorted(by: byTime) where !item.faces.isEmpty {
            if Task.isCancelled { return [] }
            guard seen.insert(id).inserted else { continue }
            let ordered = item.faces.sorted {
                let a = $0.box.width * $0.box.height, b = $1.box.width * $1.box.height
                return a == b ? $0.box.minX < $1.box.minX : a > b
            }
            for (index, face) in ordered.enumerated() {
                guard !face.box.isEmpty, let vector = FaceEncoder.normalized(face.vector) else { continue }
                let photo = FaceSample(id: id, key: "\(id):\(index)", box: face.box, score: item.score)
                switch vector.count {
                case FaceEncoder.embeddingSize:
                    known.add(vector, photo: photo, threshold: 0.45)
                case 768:
                    fallback.add(vector, photo: photo, threshold: 0.91)
                default: continue
                }
            }
        }
        return (known.groups + fallback.groups).sorted {
            $0.members.count == $1.members.count ? $0.id < $1.id : $0.members.count > $1.members.count
        }
    }
}

private struct FaceSample {
    let id: String
    let key: String
    let box: CGRect
    let score: Int
    var coverValue: CGFloat { CGFloat(score) / 100 + min(1, sqrt(box.width * box.height) * 3) }
}

private struct FaceIndex {
    private(set) var groups: [PersonCluster] = []
    private var coverValues: [CGFloat] = []
    private var sums: [[Float]] = []
    private var centers: [Float] = []
    private var similarities: [Float] = []

    mutating func add(_ vector: [Float], photo: FaceSample, threshold: Float) {
        var match: Int?
        if !groups.isEmpty {
            // One Accelerate matrix-vector product per face. Complexity scales with
            // people, not photos. Avoid allocating a pairwise face-distance matrix.
            vDSP_mmul(centers, 1, vector, 1, &similarities, 1, vDSP_Length(groups.count),
                      1, vDSP_Length(vector.count))
            var best = threshold
            for i in similarities.indices where similarities[i] > best {
                // Two different faces in one group photo cannot be the same member.
                guard groups[i].members.last != photo.id else { continue }
                best = similarities[i]
                match = i
            }
        }
        guard let i = match else {
            sums.append(vector)
            centers.append(contentsOf: vector)
            similarities.append(0)
            groups.append(PersonCluster(id: photo.key, members: [photo.id], cover: photo.id, box: photo.box))
            coverValues.append(photo.coverValue)
            return
        }
        sums[i] = vDSP.add(sums[i], vector)
        if let centroid = FaceEncoder.normalized(sums[i]) {
            let offset = i * vector.count
            centers.replaceSubrange(offset..<(offset + vector.count), with: centroid)
        }
        groups[i].members.append(photo.id)
        if photo.coverValue > coverValues[i] {
            coverValues[i] = photo.coverValue
            groups[i].box = photo.box
            groups[i].cover = photo.id
        }
    }
}

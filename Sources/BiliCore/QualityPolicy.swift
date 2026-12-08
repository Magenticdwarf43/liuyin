import Foundation

public enum QualityPolicy {
    public static func select(tracks: [AudioTrack], preference: QualityPreference, throughput: Double?) -> AudioTrack? {
        let ordered = tracks.sorted { $0.rank == $1.rank ? $0.bandwidth > $1.bandwidth : $0.rank > $1.rank }
        switch preference {
        case let .manual(id):
            if let exact = ordered.first(where: { $0.id == id }) { return exact }
            return ordered.first { $0.rank <= AudioTrack.rank(for: id) && $0.id != 30250 }
        case .automatic:
            // 杜比是不同的声道体验，自动档优先选择立体声音轨。
            let stereo = ordered.filter { $0.id != 30250 }
            if let throughput, throughput.isFinite, throughput > 0 {
                return stereo.first { $0.bandwidth * 1.5 <= throughput } ?? stereo.last ?? ordered.last
            }
            return stereo.first { $0.id != 30251 } ?? stereo.first ?? ordered.first
        }
    }
}

public struct AdaptiveQualityPolicy {
    private var lastSwitch: TimeInterval = -.infinity
    public init() {}
    public mutating func recommend(tracks: [AudioTrack], current: AudioTrack, buffered: Double, throughput: Double?, stalled: Bool, now: TimeInterval) -> AudioTrack? {
        guard now - lastSwitch >= 30 else { return nil }
        var candidate = QualityPolicy.select(tracks: tracks, preference: .automatic, throughput: throughput)
        if stalled || buffered < 2 {
            if candidate == nil || candidate!.rank >= current.rank {
                candidate = tracks.filter { $0.rank < current.rank && $0.id != 30250 }.max { $0.rank < $1.rank }
            }
            guard let next = candidate, next.rank < current.rank else { return nil }
            lastSwitch = now
            return next
        }
        guard buffered >= 15, throughput != nil, let next = candidate, next.rank > current.rank else { return nil }
        lastSwitch = now
        return next
    }
}

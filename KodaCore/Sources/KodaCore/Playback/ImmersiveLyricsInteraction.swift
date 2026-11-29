import Foundation

public enum ImmersiveLyricsInteraction: String, Codable, CaseIterable, Hashable, Sendable {
    case disabled, hold, doubleTap, singleTap

    public enum Gesture: Equatable, Sendable { case tap, doubleTap, hold, scroll, follow }
    public enum Action: Equatable, Sendable { case none, controls, seek(TimeInterval) }

    public func action(for gesture: Gesture, time: TimeInterval?, offset: TimeInterval,
                       interactive: Bool) -> Action {
        guard interactive else { return .none }
        let matches = (self == .singleTap && gesture == .tap) || (self == .doubleTap && gesture == .doubleTap)
            || (self == .hold && gesture == .hold)
        if matches, let time, time.isFinite, time >= 0, offset.isFinite, (time + offset).isFinite {
            return .seek(max(0, time + offset))
        }
        return gesture == .tap ? .controls : .none
    }
}

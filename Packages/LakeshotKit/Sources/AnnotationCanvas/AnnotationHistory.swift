import CoreDomain
import CoreGraphics

/// Undo/redo over whole annotation documents. Items are small value types, so snapshots are cheap.
struct AnnotationHistory: Equatable {
    private static let limit = 100
    private var past: [[AnnotationItem]] = []
    private var future: [[AnnotationItem]] = []
    private var coalescingKey: String?

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    /// Call with the document as it is right before a change.
    /// Consecutive changes with the same key (typing in one label) become a single undo step.
    mutating func record(_ items: [AnnotationItem], coalescing key: String? = nil) {
        future.removeAll()
        if let key, key == coalescingKey { return }
        coalescingKey = key
        past.append(items)
        if past.count > Self.limit { past.removeFirst() }
    }

    mutating func undo(current: [AnnotationItem]) -> [AnnotationItem]? {
        guard let previous = past.popLast() else { return nil }
        coalescingKey = nil
        future.append(current)
        return previous
    }

    mutating func redo(current: [AnnotationItem]) -> [AnnotationItem]? {
        guard let next = future.popLast() else { return nil }
        coalescingKey = nil
        past.append(current)
        return next
    }
}

extension AnnotationItem {
    /// False for drags too short to leave a mark on an image of this size.
    func isVisible(inImageOfWidth width: Int, height: Int) -> Bool {
        let dx = abs(endPoint.x - startPoint.x) * CGFloat(width)
        let dy = abs(endPoint.y - startPoint.y) * CGFloat(height)
        return switch tool {
        case .text, .emoji, .stepCounter: true
        case .arrow, .highlighter: hypot(dx, dy) > 6
        case .crop: dx > 12 && dy > 12
        default: dx > 3 && dy > 3
        }
    }
}

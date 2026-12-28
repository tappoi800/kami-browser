import CoreGraphics
import Foundation

/// Works out what a dragged card would do if it were dropped now. Reordering is the default;
/// a card joins another only when it lies almost exactly on it.
struct DropAim {
    /// How much of the dragged card must cover another card to join it.
    static let joinOverlap: CGFloat = 0.7

    struct Target {
        var spot: TabSession.Spot
        /// The whole cell, or the whole open group.
        var frame: CGRect
        /// The card without the edges of a stack behind it. nil for an open group.
        var card: CGRect?
        /// The open group the tab is shown in; nil for groups in the main grid.
        var parent: UUID?
        /// Reading order in the grid.
        var order: Int
        var isDragged = false
    }

    struct Result: Equatable {
        var spot: TabSession.Spot
        var side: TabSession.Side
    }

    static func aim(card: CGRect, draggedParent: UUID?, draggedOrder: Int, targets: [Target]) -> Result? {
        let centre = CGPoint(x: card.midX, y: card.midY)
        // Over an open group: a place among its tabs. Otherwise: a place among the groups.
        let zone = targets.first { $0.parent == nil && $0.card == nil && !$0.isDragged && $0.frame.contains(centre) }
        var zoneID: UUID?
        if let zone, case .group(let id) = zone.spot { zoneID = id }
        let near = targets.filter { $0.parent == zoneID }
            .min { distance(centre, $0.frame) < distance(centre, $1.frame) }
        guard let near, !near.isDragged else { return nil }

        let sameList = near.parent == draggedParent
        if let other = near.card, !(zoneID != nil && sameList) {
            let shared = card.intersection(other)
            if !shared.isNull, shared.width * shared.height >= joinOverlap * card.width * card.height {
                return Result(spot: near.spot, side: .join)
            }
        }
        let side: TabSession.Side
        if sameList {
            side = near.order > draggedOrder ? .after : .before
        } else if near.card == nil {
            side = centre.y < near.frame.midY ? .before : .after
        } else {
            side = centre.x < near.frame.midX ? .before : .after
        }
        return Result(spot: near.spot, side: side)
    }

    private static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }
}

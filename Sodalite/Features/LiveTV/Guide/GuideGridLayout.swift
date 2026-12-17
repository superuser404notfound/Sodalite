#if !os(macOS)
// The guide grid is a UICollectionView driven by the focus engine. macOS has neither, and the Mac draws the channel lineup instead (GuideView).
import UIKit

/// Program cells only. The channel column and the ruler are sibling views, so this layout owns no
/// pinned supplementaries and therefore never invalidates on scroll.
final class GuideGridLayout: UICollectionViewLayout {

    static let nowLineKind = "GuideNowLine"
    static let gridLineKind = "GuideGridLine"

    /// Content-space x and width of every cell, per row, in item order, in the program area's own
    /// coordinates (x 0 is the axis start). The controller hands these over whole after each rebuild.
    /// `prepare` used to ask per item, which copied the row (channel, programs, spans) once per
    /// program and read the observed axis for placeholders: over 100 ms of a first Live TV visit on
    /// an A15 (Wohnzimmer, 2026-12-16).
    var rowSpans: [[(x: CGFloat, width: CGFloat)]] = [] { didSet { cellsDirty = true } }

    var rowHeight: CGFloat = 100 { didSet { cellsDirty = true } }
    /// Axis span times points per minute.
    var totalWidth: CGFloat = 0
    var nowX: CGFloat = 0
    /// Content-space x of every half-hour line, matching the ruler's chip edges.
    var gridlineXs: [CGFloat] = [] { didSet { cellsDirty = true } }

    private var cellAttributes: [[UICollectionViewLayoutAttributes]] = []
    private var gridlineAttributes: [UICollectionViewLayoutAttributes] = []
    private var contentHeight: CGFloat = 0
    /// UIKit calls `prepare` after every invalidation, including the now line's, which names only
    /// its own decoration and fires on each visit to the tab and once a minute after. Rebuilding
    /// every cell's attributes then was the bulk of a Live TV tab switch (Wohnzimmer, 2026-12-17),
    /// so the cells are rebuilt only when their inputs or the data source changed.
    private var cellsDirty = true

    /// A bare `invalidateLayout()` does not reliably arrive with `invalidateEverything` set, so it
    /// marks the cells itself.
    override func invalidateLayout() {
        cellsDirty = true
        super.invalidateLayout()
    }

    override func invalidateLayout(with context: UICollectionViewLayoutInvalidationContext) {
        if context.invalidateEverything || context.invalidateDataSourceCounts {
            cellsDirty = true
        }
        super.invalidateLayout(with: context)
    }

    override func prepare() {
        super.prepare()
        guard cellsDirty else { return }
        cellsDirty = false
        contentHeight = CGFloat(rowSpans.count) * rowHeight
        cellAttributes = rowSpans.enumerated().map { section, spans in
            let y = CGFloat(section) * rowHeight
            return spans.enumerated().map { item, span in
                let (x, width) = span
                let attributes = UICollectionViewLayoutAttributes(
                    forCellWith: IndexPath(item: item, section: section))
                attributes.frame = CGRect(x: x, y: y, width: max(width, 1), height: rowHeight)
                return attributes
            }
        }
        // Gridlines span the full content height at zIndex -1 so programs and the now line draw on top.
        gridlineAttributes = gridlineXs.enumerated().map { index, x in
            let attributes = UICollectionViewLayoutAttributes(
                forDecorationViewOfKind: Self.gridLineKind, with: IndexPath(item: index, section: 0))
            attributes.frame = CGRect(x: x, y: 0, width: 1, height: contentHeight)
            attributes.zIndex = -1
            return attributes
        }
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: max(totalWidth, 1), height: contentHeight)
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard indexPath.section < cellAttributes.count,
              indexPath.item < cellAttributes[indexPath.section].count else { return nil }
        return cellAttributes[indexPath.section][indexPath.item]
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        let sectionCount = cellAttributes.count
        guard sectionCount > 0, rowHeight > 0 else { return [] }
        var result = gridlineAttributes.filter { $0.frame.intersects(rect) }
        let firstRow = max(0, Int(rect.minY / rowHeight))
        let lastRow = min(sectionCount - 1, Int(rect.maxY / rowHeight))
        if firstRow <= lastRow {
            for section in firstRow...lastRow {
                result.append(contentsOf: cellAttributes[section].filter { $0.frame.intersects(rect) })
            }
        }
        if let now = nowLineAttributes(), now.frame.intersects(rect) { result.append(now) }
        return result
    }

    override func layoutAttributesForDecorationView(
        ofKind elementKind: String, at indexPath: IndexPath
    ) -> UICollectionViewLayoutAttributes? {
        switch elementKind {
        case Self.nowLineKind:
            nowLineAttributes()
        case Self.gridLineKind:
            indexPath.item < gridlineAttributes.count ? gridlineAttributes[indexPath.item] : nil
        default:
            nil
        }
    }

    private func nowLineAttributes() -> UICollectionViewLayoutAttributes? {
        guard contentHeight > 0, nowX >= 0, nowX <= totalWidth else { return nil }
        let attributes = UICollectionViewLayoutAttributes(
            forDecorationViewOfKind: Self.nowLineKind, with: IndexPath(item: 0, section: 0))
        attributes.frame = CGRect(x: nowX - 1, y: 0, width: 2, height: contentHeight)
        attributes.zIndex = 3
        return attributes
    }
}
#endif

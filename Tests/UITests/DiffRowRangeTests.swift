import Foundation
import Testing
@testable import UI

@Suite struct DiffRowRangeTests {
    @Test func normalRange() {
        #expect(DiffRowRange.visibleRows(minY: 25, maxY: 61, rowHeight: 20, count: 100) == 1...4)
    }

    @Test func rectAboveTopIsClampedOrEmpty() {
        #expect(DiffRowRange.visibleRows(minY: -40, maxY: 30, rowHeight: 20, count: 100) == 0...2)
        #expect(DiffRowRange.visibleRows(minY: -80, maxY: -20, rowHeight: 20, count: 100) == nil)
    }

    @Test func zeroOrInvalidRowHeight() {
        #expect(DiffRowRange.visibleRows(minY: 0, maxY: 50, rowHeight: 0, count: 10) == nil)
        #expect(DiffRowRange.visibleRows(minY: 0, maxY: 50, rowHeight: -1, count: 10) == nil)
        #expect(DiffRowRange.visibleRows(minY: 0, maxY: 50, rowHeight: .nan, count: 10) == nil)
        #expect(DiffRowRange.row(at: 10, rowHeight: 0, count: 10) == nil)
    }

    @Test func nonFiniteInputs() {
        #expect(DiffRowRange.visibleRows(minY: .nan, maxY: 10, rowHeight: 20, count: 10) == nil)
        #expect(DiffRowRange.visibleRows(minY: .infinity, maxY: .infinity, rowHeight: 20, count: 10) == nil)
        #expect(DiffRowRange.visibleRows(minY: 0, maxY: .infinity, rowHeight: 20, count: 10) == nil)
        #expect(DiffRowRange.row(at: .nan, rowHeight: 20, count: 10) == nil)
        #expect(DiffRowRange.row(at: -.infinity, rowHeight: 20, count: 10) == nil)
    }

    @Test func nullRectFromIntersectionIsSafe() {
        let rect = CGRect(x: 0, y: -50, width: 10, height: 10).intersection(CGRect(x: 0, y: 0, width: 10, height: 100))
        #expect(rect.isNull)
        #expect(DiffRowRange.visibleRows(minY: rect.minY, maxY: rect.maxY, rowHeight: 20, count: 5) == nil)
    }

    @Test func emptyDocument() {
        #expect(DiffRowRange.visibleRows(minY: 0, maxY: 50, rowHeight: 20, count: 0) == nil)
        #expect(DiffRowRange.row(at: 0, rowHeight: 20, count: 0) == nil)
    }

    @Test func rectPastBottom() {
        #expect(DiffRowRange.visibleRows(minY: 500, maxY: 600, rowHeight: 20, count: 10) == nil)
        #expect(DiffRowRange.visibleRows(minY: 150, maxY: 600, rowHeight: 20, count: 10) == 7...9)
    }

    @Test func rowAtBounds() {
        #expect(DiffRowRange.row(at: -1, rowHeight: 20, count: 10) == nil)
        #expect(DiffRowRange.row(at: 0, rowHeight: 20, count: 10) == 0)
        #expect(DiffRowRange.row(at: 199, rowHeight: 20, count: 10) == 9)
        #expect(DiffRowRange.row(at: 200, rowHeight: 20, count: 10) == nil)
    }

    @Test func bottomOverscrollBeyondContentHeight() {
        // 10 строк по 20 pt: содержимое 200 pt; резиновая прокрутка вниз даёт rect за концом.
        #expect(DiffRowRange.visibleRows(minY: 180, maxY: 260, rowHeight: 20, count: 10) == 9...9)
        #expect(DiffRowRange.visibleRows(minY: 200, maxY: 260, rowHeight: 20, count: 10) == nil)
        #expect(DiffRowRange.visibleRows(minY: 0, maxY: 10_000, rowHeight: 20, count: 10) == 0...9)
        #expect(DiffRowRange.visibleRows(minY: 1e300, maxY: 1e308, rowHeight: 20, count: 10) == nil)
        let rect = CGRect(x: 0, y: 250, width: 10, height: 40).intersection(CGRect(x: 0, y: 0, width: 10, height: 200))
        #expect(rect.isNull)
        #expect(DiffRowRange.visibleRows(minY: rect.minY, maxY: rect.maxY, rowHeight: 20, count: 10) == nil)
    }
}

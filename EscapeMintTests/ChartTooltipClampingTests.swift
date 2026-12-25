import CoreGraphics
import XCTest
@testable import EscapeMint

final class ChartTooltipClampingTests: XCTestCase {

    private let plotFrame = CGRect(x: 40, y: 10, width: 260, height: 140)

    func testNormalTooltipPositionsRightOfLeftHalfHover() {
        let size = CGSize(width: 100, height: 60)
        let center = clampedTooltipCenter(xPos: 100, plotFrame: plotFrame, tooltipSize: size)

        // Placed to the right of xPos (100 + 50 + 10 = 160), comfortably inside [94, 246].
        XCTAssertEqual(center.x, 160, accuracy: 0.01)
        // Top edge = 10 + 4 = 14 → center.y = 14 + 30 = 44.
        XCTAssertEqual(center.y, 44, accuracy: 0.01)
    }

    func testNormalTooltipPositionsLeftOfRightHalfHover() {
        let size = CGSize(width: 100, height: 60)
        let center = clampedTooltipCenter(xPos: 250, plotFrame: plotFrame, tooltipSize: size)

        // Placed to the left of xPos (250 - 50 - 10 = 190), comfortably inside [94, 246].
        XCTAssertEqual(center.x, 190, accuracy: 0.01)
        XCTAssertEqual(center.y, 44, accuracy: 0.01)
    }

    func testScaledTooltipClampsInsideLeadingAndTrailingEdges() {
        // Large accessibility-sized tooltip (200x100) inside a 260x140 plot frame.
        let size = CGSize(width: 200, height: 100)

        let rightEdgeCenter = clampedTooltipCenter(xPos: plotFrame.maxX - 5, plotFrame: plotFrame, tooltipSize: size)
        XCTAssertGreaterThanOrEqual(rightEdgeCenter.x - size.width / 2, plotFrame.minX + 4)
        XCTAssertLessThanOrEqual(rightEdgeCenter.x + size.width / 2, plotFrame.maxX - 4)

        let leftEdgeCenter = clampedTooltipCenter(xPos: plotFrame.minX + 5, plotFrame: plotFrame, tooltipSize: size)
        XCTAssertGreaterThanOrEqual(leftEdgeCenter.x - size.width / 2, plotFrame.minX + 4)
        XCTAssertLessThanOrEqual(leftEdgeCenter.x + size.width / 2, plotFrame.maxX - 4)

        // Top and bottom stay within plot bounds.
        XCTAssertGreaterThanOrEqual(leftEdgeCenter.y - size.height / 2, plotFrame.minY + 4)
        XCTAssertLessThanOrEqual(leftEdgeCenter.y + size.height / 2, plotFrame.maxY - 4)
    }

    func testOversizedTooltipCentersInPlotFrame() {
        let oversized = CGSize(width: 320, height: 180)
        let center = clampedTooltipCenter(xPos: plotFrame.minX + 10, plotFrame: plotFrame, tooltipSize: oversized)

        XCTAssertEqual(center.x, plotFrame.midX, accuracy: 0.01)
        XCTAssertEqual(center.y, plotFrame.midY, accuracy: 0.01)
    }
}

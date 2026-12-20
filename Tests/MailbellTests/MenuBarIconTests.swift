@testable import mailbell
import XCTest

final class MenuBarIconTests: XCTestCase {
    func testEachStatusMapsToItsStyle() {
        XCTAssertEqual(MenuBarIcon.style(for: .connected), .solid)
        XCTAssertEqual(MenuBarIcon.style(for: .signedOut), .outline)
        XCTAssertEqual(MenuBarIcon.style(for: .connecting), .badge)
        XCTAssertEqual(MenuBarIcon.style(for: .reconnecting), .badge)
        XCTAssertEqual(MenuBarIcon.style(for: .reauthRequired), .slash)
        XCTAssertEqual(MenuBarIcon.style(for: .error), .slash)
    }

    func testImagesAreMenuBarSizedTemplates() {
        for style in MenuBarIcon.Style.allCases {
            let image = MenuBarIcon.makeImage(style)
            XCTAssertTrue(image.isTemplate, "\(style)")
            XCTAssertEqual(image.size, NSSize(width: 18, height: 18), "\(style)")
        }
    }

    func testEveryStatusHasAnImageWithItsOwnDescription() {
        XCTAssertEqual(MenuBarIcon.image(for: .connected).accessibilityDescription, "Mailbell, connected")
        XCTAssertEqual(MenuBarIcon.image(for: .signedOut).accessibilityDescription, "Mailbell, not connected")
        XCTAssertEqual(MenuBarIcon.image(for: .reconnecting).accessibilityDescription, "Mailbell, connecting")
        XCTAssertEqual(MenuBarIcon.image(for: .error).accessibilityDescription, "Mailbell, needs attention")
    }

    func testSolidBellIsUprightWithTheFlapCutOut() throws {
        let alpha = try alphaSampler(for: .solid)
        XCTAssertGreaterThan(alpha(9, 3), 0.9, "dome, near the top")
        XCTAssertLessThan(alpha(9, 10.2), 0.3, "tip of the flap cut")
        XCTAssertGreaterThan(alpha(9, 13), 0.9, "body, below the flap")
        XCTAssertLessThan(alpha(2, 3), 0.1, "empty corner beside the dome")
    }

    /// Returns the alpha at a point given in points from the top-left corner, read from a 4x render.
    private func alphaSampler(for style: MenuBarIcon.Style) throws -> (CGFloat, CGFloat) -> CGFloat {
        let pixels = 72
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        MenuBarIcon.makeImage(style).draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        return { horizontal, vertical in
            bitmap.colorAt(x: Int(horizontal * 4), y: Int(vertical * 4))?.alphaComponent ?? -1
        }
    }

    func testEachStyleDrawsADifferentImage() throws {
        let renders = try MenuBarIcon.Style.allCases.map { style in
            try XCTUnwrap(MenuBarIcon.makeImage(style).tiffRepresentation, "\(style)")
        }
        XCTAssertEqual(Set(renders).count, MenuBarIcon.Style.allCases.count)
    }
}

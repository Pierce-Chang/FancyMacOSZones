import CoreGraphics
import XCTest
@testable import ZonesCore

/// Shorthand for `CGRect(x:y:width:height:)`.
func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: width, height: height)
}

func assertRect(
    _ actual: CGRect,
    _ expected: CGRect,
    accuracy: CGFloat = 1e-9,
    _ message: String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    XCTAssertEqual(actual.origin.x, expected.origin.x, accuracy: accuracy, "x \(message) \(actual)", file: file, line: line)
    XCTAssertEqual(actual.origin.y, expected.origin.y, accuracy: accuracy, "y \(message) \(actual)", file: file, line: line)
    XCTAssertEqual(actual.size.width, expected.size.width, accuracy: accuracy, "width \(message) \(actual)", file: file, line: line)
    XCTAssertEqual(actual.size.height, expected.size.height, accuracy: accuracy, "height \(message) \(actual)", file: file, line: line)
}

func assertRects(
    _ actual: [CGRect],
    _ expected: [CGRect],
    accuracy: CGFloat = 1e-9,
    _ message: String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    XCTAssertEqual(actual.count, expected.count, "count \(message)", file: file, line: line)
    for (index, (actualRect, expectedRect)) in zip(actual, expected).enumerated() {
        assertRect(actualRect, expectedRect, accuracy: accuracy, "\(message) [\(index)]", file: file, line: line)
    }
}

func isWholeNumber(_ value: CGFloat) -> Bool {
    value.rounded() == value
}

/// Decodes an `AppConfig` from a JSON string through the production entry point.
func decodeConfig(_ json: String) throws -> AppConfig {
    try AppConfig.decode(from: Data(json.utf8))
}

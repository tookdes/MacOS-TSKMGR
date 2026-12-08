import XCTest
@testable import CPUFrequencyTierReference

final class CPUFrequencyTierReferenceTests: XCTestCase {
    func testFrequencyNormalization() {
        XCTAssertEqual(CPUFrequencyTierReference.normalizeToHertz(3_500_000_000), 3_500_000_000)
        XCTAssertEqual(CPUFrequencyTierReference.normalizeToHertz(3_500_000), 3_500_000_000)
    }

    func testClassicPerformanceEfficiencyDetection() {
        let candidates = [
            ReferenceFrequencyCandidate(
                propertyName: "voltage-states1-sram",
                rawValue: 2_000_000,
                normalizedHertz: 2_000_000_000
            ),
            ReferenceFrequencyCandidate(
                propertyName: "voltage-states5-sram",
                rawValue: 3_500_000,
                normalizedHertz: 3_500_000_000
            )
        ]
        XCTAssertEqual(CPUFrequencyTierReference.detectMode(from: candidates), .performanceEfficiency)
        XCTAssertEqual(CPUFrequencyTierReference.expectedTierCount(for: .performanceEfficiency), 2)
    }

    func testSingleTierCount() {
        XCTAssertEqual(CPUFrequencyTierReference.expectedTierCount(for: .singlePerformanceTier), 1)
    }
}

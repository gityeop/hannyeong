import Foundation
import XCTest
@testable import HannyeongCore

final class UsageStatsTests: XCTestCase {
    private func stats() throws -> (UsageStats, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let url = folder.appendingPathComponent("usage-stats.json")
        return (UsageStats(url: url, defaults: defaults, saveDelay: .milliseconds(0)), url)
    }

    func testLanguageChangeBetweenAutomaticWordsCountsAsSwitch() throws {
        let (stats, _) = try stats()
        stats.recordWord(korean: true, automatic: true, app: "com.example.chat")
        stats.recordWord(korean: false, automatic: true, app: "com.example.chat")
        stats.recordWord(korean: false, automatic: true, app: "com.example.chat")
        stats.recordWord(korean: true, automatic: true, app: "com.example.mail")
        let record = stats.snapshot()
        XCTAssertEqual(record.total.words, 4)
        XCTAssertEqual(record.total.autoSwitches, 2)
        XCTAssertEqual(record.apps["com.example.chat"]?.autoSwitches, 1)
        XCTAssertEqual(record.apps["com.example.mail"]?.autoSwitches, 1)
    }

    func testManualWordIsNotCountedButSetsLanguage() throws {
        let (stats, _) = try stats()
        stats.recordWord(korean: true, automatic: false, app: nil)
        stats.recordWord(korean: false, automatic: true, app: nil)
        XCTAssertEqual(stats.snapshot().total.words, 1)
        XCTAssertEqual(stats.snapshot().total.autoSwitches, 1)
    }

    func testSavedTimeUsesStatedAssumptions() throws {
        let (stats, _) = try stats()
        stats.recordWord(korean: true, automatic: true, app: nil)
        stats.recordWord(korean: false, automatic: true, app: nil)
        stats.record(.priorWordCorrection, app: nil)
        stats.record(.commandToggle, app: nil)
        stats.record(.candidateCorrection, app: nil)
        stats.record(.selectionConversion, app: nil)
        let total = stats.snapshot().total
        XCTAssertEqual(total.helps, 5)
        XCTAssertEqual(total.savedSeconds, 1 + 3 + 2 + 2 + 3)
    }

    func testCountsPersistWithoutText() throws {
        let (stats, url) = try stats()
        stats.recordWord(korean: true, automatic: true, app: "com.example.chat")
        stats.record(.commandToggle, app: "com.example.chat")
        stats.flush()
        let reloaded = UsageStats(url: url, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        XCTAssertEqual(reloaded.snapshot(), stats.snapshot())
        let json = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(json.contains("안녕"))
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testDisabledRecordingKeepsNothing() throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set(false, forKey: UsageStats.enabledKey)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        let stats = UsageStats(url: url, defaults: defaults)
        stats.recordWord(korean: true, automatic: true, app: nil)
        stats.record(.commandToggle, app: nil)
        XCTAssertEqual(stats.snapshot(), UsageRecord())
    }

    func testOlderFileWithMissingCountersStillLoads() throws {
        let data = Data(#"{"days":{"2026-12-01":{"words":3}},"apps":{}}"#.utf8)
        let record = try JSONDecoder().decode(UsageRecord.self, from: data)
        XCTAssertEqual(record.days["2026-12-01"]?.words, 3)
        XCTAssertEqual(record.days["2026-12-01"]?.autoSwitches, 0)
    }

    func testKoreanDetection() {
        XCTAssertTrue(UsageStats.isKorean("안녕"))
        XCTAssertTrue(UsageStats.isKorean("iPhone케이스"))
        XCTAssertFalse(UsageStats.isKorean("hello"))
    }
}

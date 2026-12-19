import XCTest
import Carbon.HIToolbox
import Combine
@testable import RewindCore

@MainActor
final class RewindSettingsTests: XCTestCase {

    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "RewindSettingsTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testDefaults() {
        let settings = RewindSettings(defaults: defaults)
        XCTAssertEqual(settings.clipDuration, 10)
        XCTAssertTrue(settings.keyboardShortcutEnabled)
        XCTAssertEqual(settings.saveLocation, "Desktop")
        XCTAssertEqual(settings.selectedDisplayID, 0)
        XCTAssertEqual(settings.captureFrameRate, 30)
        XCTAssertEqual(settings.shortcutMenuString, "⇧⌘R")
        XCTAssertEqual(settings.bufferDuration, 15)
    }

    func testChangesPersistAcrossInstances() {
        let settings = RewindSettings(defaults: defaults)
        settings.clipDuration = 45
        settings.captureFrameRate = 15
        settings.keyboardShortcutEnabled = false
        settings.selectedDisplayID = 7
        settings.shortcutKeyCode = kVK_ANSI_K
        settings.shortcutModifiers = controlKey | optionKey

        let reloaded = RewindSettings(defaults: defaults)
        XCTAssertEqual(reloaded.clipDuration, 45)
        XCTAssertEqual(reloaded.captureFrameRate, 15)
        XCTAssertFalse(reloaded.keyboardShortcutEnabled)
        XCTAssertEqual(reloaded.selectedDisplayID, 7)
        XCTAssertEqual(reloaded.shortcutMenuString, "⌃⌥K")
    }

    func testInvalidStoredValuesFallBackToSafeOnes() {
        defaults.set(0, forKey: "captureFrameRate")
        defaults.set(900.0, forKey: "clipDuration")
        defaults.set(-4, forKey: "selectedDisplayID")

        let settings = RewindSettings(defaults: defaults)
        XCTAssertEqual(settings.captureFrameRate, 30)
        XCTAssertEqual(settings.clipDuration, RewindSettings.maxDuration)
        XCTAssertEqual(settings.selectedDisplayID, 0)
    }

    func testSaveURL() {
        let settings = RewindSettings(defaults: defaults)
        XCTAssertEqual(settings.saveURL.lastPathComponent, "Desktop")

        settings.saveLocation = "Downloads"
        XCTAssertEqual(settings.saveURL.lastPathComponent, "Downloads")

        settings.saveLocation = "Custom"
        XCTAssertEqual(settings.saveURL.lastPathComponent, "Desktop", "custom with no path falls back")

        settings.customSavePath = "/tmp/clips"
        XCTAssertEqual(settings.saveURL.path, "/tmp/clips")
    }

    func testPublishersFireOnlyForTheirOwnKey() {
        let settings = RewindSettings(defaults: defaults)
        var durations: [Double] = []
        var frameRates: [Int] = []
        var cancellables = Set<AnyCancellable>()

        settings.$clipDuration.dropFirst().sink { durations.append($0) }.store(in: &cancellables)
        settings.$captureFrameRate.dropFirst().sink { frameRates.append($0) }.store(in: &cancellables)

        settings.clipDuration = 20
        settings.saveLocation = "Documents"
        defaults.set("unrelated", forKey: "someOtherKey")

        XCTAssertEqual(durations, [20])
        XCTAssertEqual(frameRates, [])
    }

    func testKeyNames() {
        XCTAssertEqual(RewindSettings.keyCodeToString(kVK_ANSI_R), "R")
        XCTAssertEqual(RewindSettings.keyCodeToString(kVK_F5), "F5")
        XCTAssertEqual(RewindSettings.keyCodeToString(999), "Key 999")
        XCTAssertEqual(
            RewindSettings.nsModifiersToCarbonModifiers([.command, .shift]),
            UInt32(cmdKey | shiftKey)
        )
    }

    func testFunctionAndKeypadKeysHaveNames() {
        XCTAssertEqual(RewindSettings.keyCodeToString(kVK_F19), "F19")
        XCTAssertEqual(RewindSettings.keyCodeToString(kVK_ANSI_Keypad5), "Num 5")
    }

    func testShortcutValidation() {
        XCTAssertTrue(RewindSettings.isValidShortcut(keyCode: kVK_ANSI_K, modifiers: cmdKey | shiftKey))
        XCTAssertTrue(RewindSettings.isValidShortcut(keyCode: kVK_ANSI_K, modifiers: optionKey))
        XCTAssertTrue(RewindSettings.isValidShortcut(keyCode: kVK_F19, modifiers: 0))
        XCTAssertFalse(RewindSettings.isValidShortcut(keyCode: kVK_ANSI_K, modifiers: 0))
        XCTAssertFalse(RewindSettings.isValidShortcut(keyCode: kVK_ANSI_K, modifiers: shiftKey))
    }

    func testCaptureQualityDefaultsToHighAndPersists() {
        let settings = RewindSettings(defaults: defaults)
        XCTAssertEqual(settings.captureQuality, .high)

        settings.captureQuality = .maximum
        XCTAssertEqual(RewindSettings(defaults: defaults).captureQuality, .maximum)

        defaults.set("nonsense", forKey: "captureQuality")
        XCTAssertEqual(RewindSettings(defaults: defaults).captureQuality, .high)
    }

    func testCaptureQualityLevels() {
        XCTAssertFalse(CaptureQuality.standard.usesNativeResolution)
        XCTAssertTrue(CaptureQuality.high.usesNativeResolution)
        XCTAssertTrue(CaptureQuality.maximum.usesNativeResolution)
        XCTAssertGreaterThan(CaptureQuality.maximum.bufferBitsPerPixel, CaptureQuality.high.bufferBitsPerPixel)
        XCTAssertGreaterThan(CaptureQuality.maximum.exportBitsPerPixel, CaptureQuality.high.exportBitsPerPixel)
    }
}

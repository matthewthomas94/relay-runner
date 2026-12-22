import AppKit
import SwiftUI
import XCTest
@testable import relay_runner

/// macOS 27.3 (user, 2026-12-21): apps are added through System Settings'
/// + button, so a guide card replaces the "Drag me" tile; and Settings resets
/// only the permissions to redo onboarding.
@MainActor
final class PermissionGuideTests: XCTestCase {
    private let sequoia = OperatingSystemVersion(majorVersion: 15, minorVersion: 4, patchVersion: 0)
    private let early27 = OperatingSystemVersion(majorVersion: 27, minorVersion: 2, patchVersion: 1)
    private let current = OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0)
    private let later = OperatingSystemVersion(majorVersion: 28, minorVersion: 0, patchVersion: 0)

    func testTheGuideReplacesTheDragTileFromMacOS27Point3() {
        for kind in [PermissionKind.accessibility, .screenRecording, .inputMonitoring] {
            XCTAssertFalse(PermissionGuide.applies(to: kind, operatingSystem: sequoia))
            XCTAssertFalse(PermissionGuide.applies(to: kind, operatingSystem: early27))
            XCTAssertTrue(PermissionGuide.applies(to: kind, operatingSystem: current))
            XCTAssertTrue(PermissionGuide.applies(to: kind, operatingSystem: later))
        }
        XCTAssertFalse(PermissionGuide.applies(to: .microphone, operatingSystem: current), "The microphone asks in a prompt")
        XCTAssertFalse(PermissionGuide.applies(to: .camera, operatingSystem: current))
    }

    func testControlOfTheMacWalksThroughPlusRecentlyRequestedOverrideTheFiveWarningsAndAllow() throws {
        let content = try XCTUnwrap(PermissionGuide.content(for: .accessibility))
        XCTAssertEqual(content.steps.map(\.control), [
            .plusButton,
            .recentlyRequested,
            .button("Override System Protections", .plain),
            .fiveOKs,
            .button("Allow System & App Protection Override", .warning),
        ])
        XCTAssertTrue(content.explainsWarnings)
        XCTAssertEqual(try XCTUnwrap(content.steps[2].note), "Not Choose Apps: Relay types and clicks in whichever app you’re using.")
        XCTAssertEqual(PermissionGuide.warnings.count, 5, "macOS shows five warnings")
    }

    /// A new install is not listed: it is added through + and the file picker.
    func testScreenRecordingAndInputMonitoringAddTheAppThroughPlusAndTheFilePicker() throws {
        let content = try XCTUnwrap(PermissionGuide.content(for: .screenRecording))
        XCTAssertEqual(content.steps.map(\.control),
                       [.plusButton, .openPanel, .appSwitch, .button("Quit & Reopen", .accent)])
        XCTAssertEqual(content.steps[1].title, "Click Applications, choose Relay Runner, then click Open")
        let input = try XCTUnwrap(PermissionGuide.content(for: .inputMonitoring))
        XCTAssertEqual(input.steps.map(\.control), [.plusButton, .openPanel, .appSwitch])
    }

    func testTheGuideSitsBesideSystemSettingsWithItsTopOnTheWindowsTop() {
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let size = CGSize(width: 360, height: 640)
        let settings = CGRect(x: 300, y: 200, width: 740, height: 640)
        let right = PermissionCompanionPlacementPlanner.planGuide(settingsFrame: settings, visibleFrame: visible, size: size)
        XCTAssertEqual(right.anchor, .right)
        XCTAssertEqual(right.frame.minX, settings.maxX + PermissionCompanionPlacementPlanner.outsideGap)
        XCTAssertEqual(right.frame.maxY, settings.maxY)
        XCTAssertFalse(right.frame.intersects(settings))

        let atRightEdge = CGRect(x: 700, y: 200, width: 740, height: 640)
        let left = PermissionCompanionPlacementPlanner.planGuide(settingsFrame: atRightEdge, visibleFrame: visible, size: size)
        XCTAssertEqual(left.anchor, .left)
        XCTAssertEqual(left.frame.maxX, atRightEdge.minX - PermissionCompanionPlacementPlanner.outsideGap)

        let wide = CGRect(x: 100, y: 100, width: 1300, height: 800)
        let edge = PermissionCompanionPlacementPlanner.planGuide(settingsFrame: wide, visibleFrame: visible, size: size)
        XCTAssertEqual(edge.anchor, .fallback)
        XCTAssertTrue(visible.contains(edge.frame))
    }

    func testTheGuideCardIsAsWideAsTheDesignAndGrowsWhenTheWarningsOpen() throws {
        let content = try XCTUnwrap(PermissionGuide.content(for: .accessibility))
        let host = NSHostingView(rootView: PermissionGuideCard(content: content, isGranted: false))
        let size = host.fittingSize
        XCTAssertEqual(size.width, PermissionGuideStyle.width, accuracy: 0.5)
        XCTAssertGreaterThan(size.height, 400)
    }

    func testThePermissionResetClearsOnlyThisAppsGrantsAndQueuesOnboarding() throws {
        XCTAssertEqual(RelayPermissionReset.tccutilArguments(bundleIdentifier: "com.relayrunner.app"),
                       ["reset", "All", "com.relayrunner.app"])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("permission-reset-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let flags = OnboardingFlagURLs(
            onboarded: directory.appendingPathComponent(".onboarded"),
            architectureVersion: directory.appendingPathComponent(".onboarding-architecture-version"),
            started: directory.appendingPathComponent(".onboarding-started"),
            sessionRun: directory.appendingPathComponent(".session-run"),
            agentChoice: directory.appendingPathComponent(".agent-choice-v1"),
            manualRedo: directory.appendingPathComponent(".onboarding-manual-redo")
        )
        try Data().write(to: flags.onboarded)
        RelayPermissionReset.queueOnboardingRedo(flagURLs: flags)
        XCTAssertTrue(FileManager.default.fileExists(atPath: flags.manualRedo.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: flags.started.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: flags.onboarded.path), "Nothing else is removed")
        XCTAssertTrue(OnboardingController.sharedOnboardingInProgress(flagURLs: flags, usesProjectRegistryV2: false))
    }

    func testSettingsOffersThePermissionResetInPlaceOfRedoOnboarding() {
        XCTAssertEqual(PermissionsSettingsTab.onboardingActionTitle, "Reset Permissions\u{2026}")
        XCTAssertTrue(PermissionsSettingsTab.onboardingRowDescription.contains("notes, tickets and settings stay"))
    }
}

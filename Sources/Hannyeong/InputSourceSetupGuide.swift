import AppKit
import HannyeongInputRuntime
import OpenDirectory
import os
import SwiftUI

/// The macOS input menu lists the input modes saved in the user's account record, and only
/// System Settings writes that list. Users who added 한녕 before it had an input mode, or who
/// never added it there, do not see 한녕 in the menu until they add it again in System Settings.
@MainActor
final class InputSourceSetupGuide: NSObject, NSWindowDelegate {
    static let shared = InputSourceSetupGuide()

    private let logger = Logger(subsystem: "com.yeop.inputmethod.Hannyeong", category: "InputSourceSetup")
    private var controller: NSWindowController?
    private var shownThisLaunch = false

    /// Shows the guide once per launch while the input menu list lacks the 한녕 input mode.
    func showIfNeeded() {
        guard !shownThisLaunch, needsSetup() else { return }
        shownThisLaunch = true
        show()
    }

    func needsSetup() -> Bool {
        do {
            return try !Self.menuSources().contains { ($0["Input Mode"] as? String) == HannyeongSourceID.mode }
        } catch {
            // Without the list there is nothing reliable to tell the user, so stay quiet.
            logger.error("Input menu source list is unavailable: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    func show() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 300),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "한녕 입력 소스 다시 추가"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentViewController = NSHostingController(rootView: InputSourceSetupView { [weak self] in
            self?.controller?.close()
        })
        window.center()
        let controller = NSWindowController(window: window)
        self.controller = controller
        AppSupport.shared.present(controller)
        logger.notice("Input source setup guide shown")
    }

    func windowWillClose(_ notification: Notification) {
        controller = nil
    }

    private static func menuSources() throws -> [[String: Any]] {
        let node = try ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeLocalNodes))
        let record = try node.record(withRecordType: kODRecordTypeUsers, name: NSUserName(), attributes: nil)
        let values = try record.values(forAttribute: "dsAttrTypeNative:inputSources")
        return try values.flatMap { value -> [[String: Any]] in
            let data = (value as? Data) ?? (value as? String)?.data(using: .utf8)
            guard let data else { return [] }
            return try PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]] ?? []
        }
    }
}

@MainActor
private struct InputSourceSetupView: View {
    let close: () -> Void
    @State private var launchFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("메뉴 막대에 한녕이 보이도록 다시 추가해 주세요").font(.system(size: 18, weight: .bold))
            Text("한녕이 새 방식으로 바뀌어서, 입력 소스 목록에서 한 번만 다시 추가하면 메뉴 막대에 한녕 아이콘이 제대로 표시됩니다.")
                .font(.system(size: 13)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SettingsCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("1. 키보드 설정에서 입력 소스의 ‘편집…’을 누릅니다.")
                    Text("2. 목록에 한녕이 있으면 선택하고 ‘−’로 지웁니다.")
                    Text("3. ‘+’ → 한국어 → 한녕을 추가합니다.")
                }
                .font(.system(size: 13))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if launchFailed {
                Text("키보드 설정을 열지 못했습니다. 시스템 설정 → 키보드에서 열어 주세요.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Spacer()
                Button("나중에", action: close)
                    .buttonStyle(SettingsSmallButtonStyle(prominent: false))
                    .accessibilityLabel("나중에")
                    .focusable(false)
                    .keyboardShortcut(.cancelAction)
                Button("키보드 설정 열기", action: openKeyboardSettings)
                    .buttonStyle(SettingsSmallButtonStyle(prominent: true))
                    .accessibilityLabel("키보드 설정 열기")
                    .focusable(false)
            }
        }
        .padding(24)
        .frame(width: 520)
        .background(.regularMaterial)
        .tint(SettingsAppearance.accent)
    }

    private func openKeyboardSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!
        if NSWorkspace.shared.open(url) {
            launchFailed = false
            close()
        } else {
            AppSupport.shared.reportConfigurationError(NSError(domain: "HannyeongInputSourceSetup", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "NSWorkspace rejected the Keyboard settings URL"]))
            launchFailed = true
        }
    }
}

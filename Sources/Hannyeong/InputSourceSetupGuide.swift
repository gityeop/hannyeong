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
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 380),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "입력 소스에 한녕 추가"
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
        VStack(alignment: .leading, spacing: 22) {
            Text("입력 소스에 한녕 추가").font(.system(size: 22, weight: .bold))
            SettingsCard {
                VStack(spacing: 14) {
                    row(title: "메뉴 막대에 한녕이 보이도록 입력 소스에 추가해 주세요",
                        detail: "이미 추가했더라도 한녕이 새 방식으로 바뀌어서, 한 번 더 추가해야 메뉴 막대에 한녕 아이콘이 제대로 표시됩니다.")
                    Divider()
                    row(title: "1. 입력 소스 편집 열기", detail: "키보드 설정의 텍스트 입력에서 입력 소스 옆 ‘편집…’을 누릅니다.") {
                        Button("키보드 설정 열기", action: openKeyboardSettings)
                            .buttonStyle(SettingsSmallButtonStyle(prominent: true))
                            .accessibilityLabel("키보드 설정 열기")
                            .focusable(false)
                    }
                    Divider()
                    row(title: "2. 기존 한녕 지우기", detail: "목록에 한녕이 이미 있으면 선택하고 ‘−’를 누릅니다. 없으면 건너뜁니다.")
                    Divider()
                    row(title: "3. 한녕 추가", detail: "‘+’ → 한국어 → 한녕을 선택하고 ‘추가’를 누릅니다.")
                }
            }
            if launchFailed {
                Text("키보드 설정을 열지 못했습니다. 시스템 설정 → 키보드에서 열어 주세요.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("나중에", action: close)
                    .buttonStyle(SettingsSmallButtonStyle())
                    .accessibilityLabel("나중에")
                    .focusable(false)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 42)
        .padding(.bottom, 22)
        .frame(width: 600)
        .background(.regularMaterial)
        .tint(SettingsAppearance.accent)
    }

    private func row(title: String, detail: String) -> some View {
        row(title: title, detail: detail) { EmptyView() }
    }

    /// Same row layout as the General settings pane: medium title, secondary detail, trailing control.
    private func row<Trailing: View>(title: String, detail: String,
                                     @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 14, weight: .medium))
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            trailing()
        }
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

import AppKit
import HannyeongInputRuntime
import SwiftUI

@MainActor
struct SettingsView: View {
    private enum Section: String, CaseIterable {
        case general = "일반", corrections = "저장된 교정", stats = "통계", information = "정보"
        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .corrections: "bookmark"
            case .stats: "chart.bar.xaxis"
            case .information: "info.circle"
            }
        }
    }

    let corrections: CorrectionsViewController
    @ObservedObject var windowActivity = SettingsWindowActivity()
    @State private var section = Section.general

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 2) {
                ForEach(Section.allCases, id: \.self) { item in
                    Button { section = item } label: {
                        HStack(spacing: 12) {
                            Image(systemName: item.symbol)
                                .font(.system(size: 18))
                                .frame(width: 22)
                                .foregroundStyle(section == item ? Color.white : SettingsAppearance.accent)
                            Text(item.rawValue).font(.system(size: 14, weight: .medium))
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(section == item ? Color.white : Color.primary)
                        .padding(.horizontal, 10)
                        .frame(height: 40)
                        .background(section == item ? SettingsAppearance.accent : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .accessibilityAddTraits(section == item ? .isSelected : [])
                }
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.top, 42)
            .frame(width: 180)
            .background(.regularMaterial)

            Divider()

            Group {
                switch section {
                case .general: GeneralSettingsView(animationsActive: windowActivity.isVisible,
                                                   hasAccessibility: windowActivity.hasAccessibility,
                                                   hasKeyboardAccess: windowActivity.hasKeyboardAccess)
                case .corrections: CorrectionsSettingsPane(controller: corrections)
                case .stats: StatsSettingsView()
                case .information: InformationSettingsView()
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 26)
            .padding(.bottom, 22)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 850, minHeight: 650)
        .background(.regularMaterial)
        .tint(SettingsAppearance.accent)
        .ignoresSafeArea()
    }
}

@MainActor
private struct GeneralSettingsView: View {
    let animationsActive: Bool
    let hasAccessibility: Bool
    let hasKeyboardAccess: Bool
    @AppStorage("composition.previewEnglish") private var previewEnglish = false
    @AppStorage(CompositionPreviewSettings.liveEnabledKey) private var liveDetectionEnabled = true
    @AppStorage(PriorWordCorrectionSettings.enabledKey) private var priorWordCorrectionEnabled = true
    @AppStorage(CompositionPreviewSettings.alternateEnabledKey) private var alternatePreviewEnabled = true
    @AppStorage(CompositionPreviewSettings.alternateSizeKey)
    private var alternatePreviewSize = CompositionPreviewSettings.AlternateSize.medium
    @State private var practiceText = ""
    @State private var commandAction: RightCommandGesture.Action?
    @State private var commandSequence = 0
    @State private var showShortcutGuide = false
    @State private var showApplicationPreviews = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("일반").font(.system(size: 22, weight: .bold))
                if !hasAccessibility || (liveDetectionEnabled && !hasKeyboardAccess) {
                    SettingsCard {
                        HStack(spacing: 16) {
                            Text("한녕의 손쉬운 사용 권한을 허용해 주세요.").font(.system(size: 14))
                            Spacer()
                            Button("손쉬운 사용 설정 열기") {
                                CommittedTextSelection.requestAccess(requiresKeyboardPosting: liveDetectionEnabled)
                            }
                            .buttonStyle(SettingsSmallButtonStyle())
                            .accessibilityIdentifier("allow-committed-text-editing")
                        }
                    }
                }
                SettingsCard {
                    VStack(spacing: 14) {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("입력 중 자동 판별").font(.system(size: 14, weight: .medium))
                                Text("타이핑하는 동안 한영을 자동으로 판별합니다.")
                                    .font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Toggle("입력 중 자동 판별", isOn: $liveDetectionEnabled)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .focusable(false)
                                .accessibilityIdentifier("live-detection-enabled")
                        }
                        Divider()
                        HStack {
                            Text("입력 중 기본 표시").font(.system(size: 14, weight: .medium))
                            Spacer()
                            PreviewLanguageToggle(english: $previewEnglish)
                            Button("앱별 설정…") { showApplicationPreviews = true }
                                .buttonStyle(SettingsSmallButtonStyle())
                                .focusable(false)
                        }
                        .disabled(liveDetectionEnabled)
                        .opacity(liveDetectionEnabled ? 0.45 : 1)
                        Divider()
                        HStack {
                            Text("반대 언어 미리보기").font(.system(size: 14, weight: .medium))
                            Spacer()
                            Toggle("반대 언어 미리보기", isOn: $alternatePreviewEnabled)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .focusable(false)
                                .accessibilityIdentifier("alternate-preview-enabled")
                        }
                        .disabled(liveDetectionEnabled)
                        .opacity(liveDetectionEnabled ? 0.45 : 1)
                        Divider()
                        HStack {
                            Text("미리보기 크기").font(.system(size: 14, weight: .medium))
                            Spacer()
                            AlternatePreviewSizePicker(size: $alternatePreviewSize)
                        }
                        .disabled(liveDetectionEnabled || !alternatePreviewEnabled)
                        .opacity(!liveDetectionEnabled && alternatePreviewEnabled ? 1 : 0.45)
                        Divider()
                        HStack {
                            Text("앞 단어 자동 교정").font(.system(size: 14, weight: .medium))
                            Spacer()
                            Toggle("앞 단어 자동 교정", isOn: $priorWordCorrectionEnabled)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .focusable(false)
                                .accessibilityIdentifier("prior-word-correction-enabled")
                        }
                        if let words = LocalModelService.learnedWords {
                            Divider()
                            LearnedWordsSettingsRow(words: words)
                        }
                    }
                }
                SettingsCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("글자 쳐보기").font(.system(size: 16, weight: .semibold))
                        TutorialPracticeField(text: $practiceText,
                                              placeholder: "안녕 hello를 입력해보세요",
                                              accessibilityLabel: "글자 쳐보기",
                                              onBeginEditing: {},
                                              onCommandAction: { action in
                                                  commandAction = action
                                                  commandSequence += 1
                                              })
                            .frame(height: 44)
                            .padding(.horizontal, 14)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
                }
                SettingsCard {
                    CommandShortcutDemos(action: commandAction, actionSequence: commandSequence,
                                         isActive: animationsActive)
                        .padding(.vertical, 12)
                }
                HStack {
                    Spacer()
                    Button("한영키 설정 안내") { showShortcutGuide = true }
                        .buttonStyle(SettingsSmallButtonStyle())
                        .focusable(false)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $showShortcutGuide) { ShortcutSetupGuide() }
        .sheet(isPresented: $showApplicationPreviews) { ApplicationPreviewSettingsView() }
    }
}

@MainActor
private struct InformationSettingsView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("정보").font(.system(size: 22, weight: .bold))
            SettingsCard {
                HStack(spacing: 16) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable().scaledToFit().frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("한녕").font(.system(size: 20, weight: .semibold))
                        Text("한영키 없이, 그냥 타이핑")
                            .font(.system(size: 13)).foregroundStyle(.secondary)
                        Text("버전 " + (Bundle.main.infoDictionary!["CFBundleShortVersionString"] as! String))
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 8)
            }
            UpdateSettingsView(updates: .shared)
            if TrainingDataRecorder.showsSetting() { TypingRecordSettingsCard() }
            Spacer(minLength: 0)
        }
    }
}

@MainActor
private struct TypingRecordSettingsCard: View {
    @AppStorage(TrainingDataRecorder.enabledKey) private var enabled = false

    var body: some View {
        SettingsCard {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("입력 기록").font(.system(size: 14, weight: .medium))
                    Text("켜면 한녕으로 입력한 단어와 한영 전환을 이 Mac에만 저장합니다. 암호 입력란은 저장하지 않습니다.")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("폴더 열기") {
                    let directory = TrainingDataRecorder.shared.directory
                    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                             attributes: [.posixPermissions: 0o700])
                    NSWorkspace.shared.open(directory)
                }
                .buttonStyle(SettingsSmallButtonStyle())
                .focusable(false)
                Toggle("입력 기록", isOn: $enabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .focusable(false)
                    .accessibilityIdentifier("typing-record-enabled")
            }
        }
    }
}

@MainActor
private struct LearnedWordsSettingsRow: View {
    let words: LearnedWordStore
    @AppStorage(LearnedWordStore.enabledKey) private var enabled = true
    @State private var isReadable = true
    @State private var confirmDelete = false

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("고친 단어 기억").font(.system(size: 14, weight: .medium))
                Text(isReadable ? "오른쪽 ⌘로 두 번 고친 단어를 기억했다가 앞 글에 맞으면 고친 대로 씁니다."
                     : "기억 파일을 읽지 못해 쓰지 않고 있습니다. 모두 지우면 다시 기억합니다.")
                    .font(.system(size: 12)).foregroundStyle(isReadable ? Color.secondary : Color.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("모두 지우기…") { confirmDelete = true }
                .buttonStyle(SettingsSmallButtonStyle())
                .focusable(false)
                .accessibilityIdentifier("learned-words-delete-all")
            Toggle("고친 단어 기억", isOn: $enabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .focusable(false)
                .accessibilityIdentifier("learned-words-enabled")
        }
        .onAppear { isReadable = words.isReadable }
        .confirmationDialog(isReadable ? "기억한 단어 \(words.entries.count)개를 모두 지울까요?" : "읽지 못한 기억 파일을 지울까요?",
                            isPresented: $confirmDelete) {
            Button("모두 지우기", role: .destructive) {
                do { try words.removeAll() } catch { AppSupport.shared.reportConfigurationError(error) }
                isReadable = words.isReadable
            }
            Button("취소", role: .cancel) {}
        }
    }
}

@MainActor
private struct CorrectionsSettingsPane: NSViewControllerRepresentable {
    let controller: CorrectionsViewController
    func makeNSViewController(context: Context) -> CorrectionsViewController {
        _ = controller.view
        controller.reload()
        return controller
    }
    func updateNSViewController(_ controller: CorrectionsViewController, context: Context) {}
}

import AppKit
import MacSweepCore
import SwiftUI

struct SettingsSheet: View {
    @ObservedObject var state: AppState
    let palette: AppPalette
    @Environment(\.dismiss) private var dismiss

    @StateObject private var newProtectedPathBox = LocalState("")
    @StateObject private var pathErrorBox = LocalState<String?>(nil)
    @StateObject private var suppressNextPathErrorClearBox = LocalState(false)
    @StateObject private var generalSaveErrorBox = LocalState<String?>(nil)
    @StateObject private var showClearHistoryConfirmation = LocalState(false)

    typealias SettingsTab = SettingsSheetTab

    private var l10n: L10n { state.l10n }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text(l10n.settings)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                Spacer()
                Button(l10n.close) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .overlay(alignment: .bottom) {
                Rectangle().fill(palette.border).frame(height: 1)
            }

            // Tab Strip
            Picker("", selection: $state.settingsTab) {
                Text(l10n.t("通用与外观", "General")).tag(SettingsTab.general)
                Text(l10n.t("系统权限", "Permissions")).tag(SettingsTab.permissions)
                Text(l10n.t("保护名单", "Skip List")).tag(SettingsTab.protection)
                Text(l10n.t("清理历史", "History")).tag(SettingsTab.history)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            if state.preferencesUnavailable {
                Text(l10n.preferencesLoadFailedWarning)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 12)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch state.settingsTab {
                    case .general:
                        generalSection.disabled(state.preferencesUnavailable)
                    case .permissions:
                        permissionsSection
                    case .protection:
                        protectionSection.disabled(state.preferencesUnavailable)
                    case .history:
                        historySection
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
        }
        .alert(clearHistoryTitle, isPresented: $showClearHistoryConfirmation.value) {
            Button(l10n.cancel, role: .cancel) {}
            Button(clearHistoryTitle, role: .destructive) { state.clearHistory() }
        } message: {
            Text(l10n.t(
                "现有清理记录会被永久删除，之后将从空白历史重新开始。",
                "Existing cleanup history will be permanently deleted. New cleanup records will start from an empty history."
            ))
        }
        .frame(width: 560, height: 470)
        .background(palette.detailBackground)
        .preferredColorScheme(palette.isDeepOcean ? .dark : nil)
        .onAppear {
            state.refreshPermissionStatus()
        }
    }

    // MARK: - General

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let err = generalSaveErrorBox.value {
                Text(err)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.danger)
            }

            settingCard(title: l10n.t("视觉主题", "Appearance")) {
                Picker(l10n.t("主题风格", "Theme"), selection: Binding(
                    get: { state.preferences.themeMode },
                    set: { state.preferences.themeMode = $0; saveGeneralPreferences() }
                )) {
                    Text(l10n.t("深海蓝暗色（默认）", "Deep Ocean Dark (Default)")).tag(ThemeMode.deepOcean)
                    Text(l10n.t("跟随系统浅色/深色", "Follow System Light/Dark")).tag(ThemeMode.system)
                }
                .pickerStyle(.radioGroup)
            }

            settingCard(title: l10n.t("界面语言", "Language")) {
                Picker(l10n.t("语言", "Language"), selection: Binding(
                    get: { state.preferences.language },
                    set: { state.preferences.language = $0; saveGeneralPreferences() }
                )) {
                    Text(l10n.t("跟随系统", "System Default")).tag(AppLanguage.system)
                    Text("简体中文").tag(AppLanguage.zhHans)
                    Text("English").tag(AppLanguage.en)
                }
                .pickerStyle(.segmented)
            }

            settingCard(title: l10n.t("默认删除方式", "Default Removal Mode")) {
                Picker("", selection: Binding(
                    get: { state.preferences.defaultRemovalMode },
                    set: { state.preferences.defaultRemovalMode = $0; saveGeneralPreferences() }
                )) {
                    Text(l10n.moveToTrashOption).tag(RemovalMode.trash)
                    Text(l10n.permanentDeleteOption).tag(RemovalMode.permanent)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            }

            settingCard(title: l10n.t("扫描范围", "Scan Scope")) {
                Toggle(l10n.t("包含 /Applications/Utilities 实用工具目录", "Include /Applications/Utilities"), isOn: Binding(
                    get: { state.preferences.includeUtilitiesFolder },
                    set: {
                        state.preferences.includeUtilitiesFolder = $0
                        saveGeneralPreferences()
                        Task { await state.scanApplications() }
                    }
                ))
                Toggle(l10n.t("在列表中显示受 SIP 保护的内置系统应用（只读）", "Show SIP-protected system apps (read-only)"), isOn: Binding(
                    get: { state.preferences.showSystemApps },
                    set: {
                        state.preferences.showSystemApps = $0
                        saveGeneralPreferences()
                        Task { await state.scanApplications() }
                    }
                ))
            }
        }
    }

    // MARK: - Permissions

    private var permissionsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingCard(title: l10n.t("完全磁盘访问权限 (Full Disk Access)", "Full Disk Access")) {
                HStack(spacing: 10) {
                    Image(systemName: state.hasFullDiskAccess ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(state.hasFullDiskAccess ? palette.success : palette.warning)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(state.hasFullDiskAccess ? l10n.fdaGranted : l10n.fdaMissing)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.primaryText)
                        Text(l10n.fdaBannerText)
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.secondaryText)
                    }
                    Spacer()
                }

                HStack {
                    Button(l10n.openSettings) {
                        state.openSystemSettings(PermissionChecker.fullDiskAccessSettingsURL)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button(l10n.t("重新检测", "Re-check")) {
                        state.refreshPermissionStatus()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            settingCard(title: l10n.t("应用管理权限 (App Management)", "App Management")) {
                Text(l10n.appManagementTip)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.secondaryText)
                HStack {
                    Button(l10n.t("打开「应用管理」设置", "Open App Management Settings")) {
                        state.openSystemSettings(PermissionChecker.appManagementSettingsURL)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button(l10n.t("在 Finder 中定位 MacSweep.app", "Reveal MacSweep.app in Finder")) {
                        state.revealSelfAppInFinder()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            settingCard(title: l10n.t("自动化 → Finder 权限", "Automation → Finder")) {
                Text(l10n.t(
                    "移除 root 权限项到废纸篓时，MacSweep 会优先委托 Finder 处理以保留「放回原处」功能。若曾拒绝授权，可在此重新开启。",
                    "When moving root-owned items to Trash, MacSweep delegates to Finder to preserve Put Back. You can re-enable Automation permission here."
                ))
                .font(.system(size: 12))
                .foregroundStyle(palette.secondaryText)
                Button(l10n.t("打开「自动化」设置", "Open Automation Settings")) {
                    state.openSystemSettings(PermissionChecker.automationSettingsURL)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    // MARK: - Protection / Skip List

    private var protectionSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            settingCard(title: l10n.protectedPathsTitle) {
                Text(l10n.protectedPathsDescription)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.secondaryText)

                HStack(spacing: 8) {
                    TextField(l10n.protectedPathPlaceholder, text: $newProtectedPathBox.value)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .onSubmit {
                            submitManualProtectedPath()
                        }
                        .onChange(of: newProtectedPathBox.value) { _, _ in
                            if suppressNextPathErrorClearBox.value {
                                suppressNextPathErrorClearBox.value = false
                            } else {
                                pathErrorBox.value = nil
                            }
                        }

                    Button(l10n.addPath) {
                        submitManualProtectedPath()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(newProtectedPathBox.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button(l10n.browsePath) {
                        pickProtectedPaths()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if let err = pathErrorBox.value {
                    Text(err)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.danger)
                }

                if state.preferences.protectedPaths.isEmpty {
                    Text(l10n.protectedPathsEmpty)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.tertiaryText)
                } else {
                    ForEach(state.preferences.protectedPaths, id: \.self) { path in
                        let exists: Bool = {
                            if state.isDemoMode {
                                return state.demoPathExists(path)
                            }
                            if FileManager.default.fileExists(atPath: path) { return true }
                            var st = stat()
                            return lstat(path, &st) == 0
                        }()
                        HStack(spacing: 8) {
                            Text(SafeFileReader.sanitizeForDisplay(path))
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(SafeFileReader.sanitizeForDisplay(path))

                            Spacer()

                            if !exists {
                                Text(l10n.pathMissingOnDisk)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(palette.warning)
                            }

                            Button {
                                state.revealInFinder(URL(fileURLWithPath: path))
                            } label: {
                                Image(systemName: "folder")
                                    .foregroundStyle(exists ? palette.secondaryText : palette.tertiaryText)
                            }
                            .buttonStyle(.plain)
                            .disabled(!exists)
                            .help(l10n.revealInFinder)

                            Button {
                                if !state.removeProtectedPath(path) {
                                    pathErrorBox.value = l10n.preferencesSaveFailedWarning
                                } else {
                                    pathErrorBox.value = nil
                                }
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(palette.danger)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            settingCard(title: l10n.t("受保护的应用 Bundle ID", "Protected App Bundle IDs")) {
                if state.preferences.protectedBundleIDs.isEmpty {
                    Text(l10n.t("暂无受保护应用。可在应用详情页点击「保护此应用」添加。", "No protected apps. Click 'Protect' on any app detail header to add."))
                        .font(.system(size: 12))
                        .foregroundStyle(palette.tertiaryText)
                } else {
                    ForEach(state.preferences.protectedBundleIDs, id: \.self) { bid in
                        HStack {
                            Text(bid)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(palette.primaryText)
                            Spacer()
                            Button {
                                state.preferences.protectedBundleIDs.removeAll { $0 == bid }
                                if !state.savePreferences() {
                                    pathErrorBox.value = l10n.preferencesSaveFailedWarning
                                } else {
                                    pathErrorBox.value = nil
                                }
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(palette.danger)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            settingCard(title: l10n.t("已忽略的残留项目", "Ignored Leftover Entries")) {
                if state.preferences.ignoredLeftoverIDs.isEmpty {
                    Text(l10n.t("暂无已忽略残留项。", "No ignored leftovers."))
                        .font(.system(size: 12))
                        .foregroundStyle(palette.tertiaryText)
                } else {
                    ForEach(state.preferences.ignoredLeftoverIDs, id: \.self) { lid in
                        HStack {
                            Text(lid)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(palette.primaryText)
                            Spacer()
                            Button {
                                state.preferences.ignoredLeftoverIDs.removeAll { $0 == lid }
                                if !state.savePreferences() {
                                    pathErrorBox.value = l10n.preferencesSaveFailedWarning
                                } else {
                                    pathErrorBox.value = nil
                                }
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(palette.danger)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    // MARK: - Cleanup History

    private var clearHistoryTitle: String {
        state.canResetUnreadableHistory
            ? l10n.t("重置历史记录", "Reset Cleanup History")
            : l10n.t("清空历史记录", "Clear Cleanup History")
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(l10n.t("最近清理记录", "Recent Cleanup History"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.primaryText)
                Spacer()
                if !state.cleanupHistory.isEmpty || state.canResetUnreadableHistory {
                    Button(clearHistoryTitle) {
                        showClearHistoryConfirmation.value = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if state.historyClearFailed {
                Text(l10n.t("无法清空历史记录。", "Could not clear cleanup history."))
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.danger)
            }
            if state.historyUnavailable {
                Text(state.canResetUnreadableHistory
                     ? l10n.t("历史记录已损坏或超过大小上限。可重置历史以恢复记录功能。", "Cleanup history is damaged or exceeds its size limit. Reset history to resume recording.")
                     : l10n.t("无法读取清理历史。请检查 history.json 及其权限。", "Could not load cleanup history. Check history.json and its permissions."))
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.warning)
            } else if state.cleanupHistory.isEmpty {
                Text(l10n.t("暂无清理记录。", "No cleanup history yet."))
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.tertiaryText)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 40)
            } else {
                ForEach(state.cleanupHistory) { rec in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(rec.actionTitle)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                            Spacer()
                            Text(ByteFormatter.format(rec.freedBytes))
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(palette.success)
                        }
                        HStack {
                            Text(l10n.formatDate(rec.date))
                            Text("·")
                            Text(l10n.isChinese ? "\(rec.itemCount) 项" : "\(rec.itemCount) items")
                            Text("·")
                            Text(rec.mode == .trash ? l10n.t("移至废纸篓", "Moved to Trash") : l10n.t("永久删除", "Deleted Permanently"))
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(palette.tertiaryText)

                        if !rec.removedPaths.isEmpty {
                            DisclosureGroup {
                                VStack(alignment: .leading, spacing: 3) {
                                    ForEach(rec.removedPaths, id: \.self) { path in
                                        Text(SafeFileReader.sanitizeForDisplay(path))
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(palette.secondaryText)
                                            .textSelection(.enabled)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    if rec.mode == .trash {
                                        Button(l10n.t("打开废纸篓（可用「放回原处」恢复）", "Open Trash (use Put Back to restore)")) {
                                            state.openDemoOrRealTrash()
                                        }
                                        .buttonStyle(.link)
                                        .font(.system(size: 11))
                                    }
                                }
                                .padding(.top, 4)
                            } label: {
                                Text(l10n.t("已移除的路径", "Removed paths"))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(palette.secondaryText)
                            }
                        }
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(palette.cardBackground.opacity(0.65))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(palette.border, lineWidth: 1)
                            )
                    )
                }
            }
        }
    }

    private func saveGeneralPreferences() {
        generalSaveErrorBox.value = state.savePreferences() ? nil : l10n.preferencesSaveFailedWarning
    }

    private func submitManualProtectedPath() {
        switch state.addProtectedPath(newProtectedPathBox.value) {
        case .added:
            newProtectedPathBox.value = ""
            pathErrorBox.value = nil
        case .invalid:
            pathErrorBox.value = l10n.invalidPathError
        case .duplicate:
            pathErrorBox.value = l10n.duplicatePathError
        case .saveFailed:
            if !newProtectedPathBox.value.isEmpty {
                suppressNextPathErrorClearBox.value = true
                newProtectedPathBox.value = ""
            }
            pathErrorBox.value = l10n.preferencesSaveFailedWarning
        }
    }

    private func pickProtectedPaths() {
        if state.isDemoMode {
            state.banner = OperationBanner(
                isError: false,
                message: l10n.t("演示模式：请使用文本框输入 /Users/alex/... 示例路径", "Demo mode: enter a /Users/alex/... path in the field"),
                showAppManagementLink: false,
                showFDALink: false
            )
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = true
        panel.resolvesAliases = false
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = l10n.addPath

        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window) { response in
                if response == .OK {
                    let saved = state.addProtectedPaths(urls: panel.urls)
                    pathErrorBox.value = saved ? nil : l10n.preferencesSaveFailedWarning
                }
            }
        } else if panel.runModal() == .OK {
            let saved = state.addProtectedPaths(urls: panel.urls)
            pathErrorBox.value = saved ? nil : l10n.preferencesSaveFailedWarning
        }
    }

    private func settingCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.primaryText)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(palette.cardBackground.opacity(0.6))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.border, lineWidth: 1)
                )
        )
    }
}

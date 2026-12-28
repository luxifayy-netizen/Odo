// INPUT: MonitorStore, TokenBarPalette, ProviderPresetCatalog, optional existing CustomProviderConfig, OAuth clients, and dismiss callback.
// OUTPUT: 2-step native macOS AddProviderSheet (catalog picker + dynamic credential/OAuth/region form with live Test Connection and unified OAuth cards).
// POS: Provider catalog picker, OAuth flows, & editor modal sheet in Sources/TokenMonitorApp/Views/AddProviderSheet.swift.

import AppKit
import SwiftUI
import TokenMonitorCore

struct AddProviderSheet: View {
    @ObservedObject var store: MonitorStore
    let palette: TokenBarPalette
    let editingConfig: CustomProviderConfig?
    let onDismiss: () -> Void

    @State private var selectedKind: ExtraProviderKind?
    @State private var isAntigravityOAuthSelected = false
    @State private var searchText = ""

    // OAuth Interactive State
    @State private var oauthTask: Task<Void, Never>? = nil
    @State private var testTask: Task<Void, Never>? = nil
    @State private var isOAuthLoading = false
    @State private var oauthSignedInIdentity: String? = nil
    @State private var oauthErrorMessage: String? = nil
    @State private var oauthAcquiredSecret = false
    @State private var copilotHost = "github.com"
    @State private var copilotDevicePrompt: GitHubDeviceCodePrompt? = nil
    @State private var copilotCodeCopied = false
    @State private var claudeSession: ClaudeOAuthSession? = nil
    @State private var claudeCodeInput = ""
    @State private var antigravityAlias = ""

    // Cached local / Keychain lookups (avoid sync disk/Keychain I/O per keystroke in body)
    @State private var cachedLocalCopilot: LocalCopilotCredential? = nil
    @State private var cachedExistingPrimary = false
    @State private var cachedExistingSecondary = false

    // Step 2 Configuration Form State
    @State private var displayName = ""
    @State private var userEditedName = false
    @State private var autoAssignedName = ""
    @State private var autoAssignedAccount = ""
    @State private var selectedRegionID = ""
    @State private var endpointURL = ""
    @State private var httpMethod = "GET"
    @State private var primarySecret = ""
    @State private var secondarySecret = ""
    @State private var accountLabel = ""
    @State private var balancePath = ""
    @State private var authHeaderName = "Authorization"
    @State private var authPrefix = "Bearer "
    @State private var newAPIUserID = ""
    @State private var zhipuTeamOrg = ""
    @State private var zhipuTeamProject = ""
    @State private var showTeamFields = false

    @State private var isTesting = false
    @State private var testSnapshot: ExternalProviderSnapshot? = nil

    private var lang: AppLanguage { store.lang }
    private var isEditing: Bool { editingConfig != nil }

    init(store: MonitorStore, palette: TokenBarPalette, editingConfig: CustomProviderConfig? = nil, initialKind: ExtraProviderKind? = nil, onDismiss: @escaping () -> Void) {
        self.store = store; self.palette = palette; self.editingConfig = editingConfig; self.onDismiss = onDismiss
        self._selectedKind = State(initialValue: editingConfig?.kind ?? initialKind)
    }

    var body: some View {
        Group {
            if isAntigravityOAuthSelected {
                antigravityOAuthView
            } else if let kind = selectedKind, let preset = ProviderPresetCatalog.descriptor(for: kind) {
                configurationView(for: preset)
            } else {
                AddProviderCatalogView(
                    searchText: $searchText,
                    configuredSlugs: Set(store.preferences.customProviders.filter(\.isEnabled).map(\.normalizedSlug)).union(store.magpieSyncedSnapshots.map { $0.providerKey.lowercased() }),
                    hasAntigravityAccount: !(store.quotas[.antigravity]?.agyxAccounts.isEmpty ?? true),
                    palette: palette, lang: lang,
                    onSelectPreset: { preset, match in
                        if match != nil { searchText = "" }
                        selectedKind = preset.kind; testSnapshot = nil; applyDefaults(for: preset, match: match)
                    },
                    onSelectAntigravityOAuth: { cancelPendingTasks(); antigravityAlias = ""; oauthErrorMessage = nil; isAntigravityOAuthSelected = true },
                    onDismiss: onDismiss
                )
            }
        }
        .frame(width: 648, height: 604)
        .background(palette.canvas)
        .onDisappear { cancelPendingTasks() }
        .onAppear {
            if let existing = editingConfig { loadFromExisting(existing) }
            else if let kind = selectedKind, let preset = ProviderPresetCatalog.descriptor(for: kind) { applyDefaults(for: preset, match: nil) }
        }
    }

    // MARK: - Shared Step 2 Header

    private func step2Header<Trailing: View>(slug: String, title: String, pill: String, note: String, showBack: Bool, onBack: @escaping () -> Void, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 10) {
            if showBack {
                Button(action: onBack) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                        Text(L10n.tr("Back", "返回", lang: lang)).font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(palette.secondaryInk).padding(.horizontal, 8).padding(.vertical, 4.5)
                    .background(RoundedRectangle(cornerRadius: 6.5, style: .continuous).fill(palette.insetSurface))
                }.buttonStyle(.plain)
            }
            ProviderIconTile(slug: slug, level: .unknown, palette: palette, tileSize: 28, iconSize: 15)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(palette.primaryInk)
                    compactPlanPill(pill, palette: palette)
                }
                Text(note).font(.system(size: 11)).foregroundStyle(palette.secondaryInk).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            trailing()
            Button(action: onDismiss) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.secondaryInk)
                    .frame(width: 24, height: 24).background(Circle().fill(palette.insetSurface))
            }.buttonStyle(.plain)
        }
        .padding(.horizontal, 18).padding(.vertical, 13)
    }

    // MARK: - Step 2A: Antigravity Google OAuth

    private var antigravityOAuthView: some View {
        VStack(alignment: .leading, spacing: 0) {
            step2Header(
                slug: "antigravity", title: "Antigravity", pill: L10n.tr("Google OAuth · Pool", "Google OAuth · 多账号", lang: lang),
                note: L10n.tr("Add a Google account directly into Odo's native Antigravity multi-account pool with automatic quota tracking and Pin Guard.", "通过 Google 浏览器 OAuth 登录，直接加入 Odo 原生 Antigravity 多账号池，自动监控配额并支持一键切号。", lang: lang),
                showBack: true, onBack: { cancelOAuthFlow(); isAntigravityOAuthSelected = false }
            ) { EmptyView() }
            Rectangle().fill(palette.hairline).frame(height: 0.75)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 14) {
                    formField(label: L10n.tr("Account Alias (Optional)", "账号别名（可选）", lang: lang)) {
                        TextField(L10n.tr("e.g. Work, Personal, Backup", "例如：主力、工作、备用", lang: lang), text: $antigravityAlias).textFieldStyle(.roundedBorder)
                    }
                    oauthBannerCard(
                        icon: "person.crop.circle.badge.plus",
                        title: L10n.tr("Sign in with Google (PKCE)", "使用 Google 账号登录（PKCE）", lang: lang),
                        subtitle: L10n.tr("Opens your default browser to authenticate with Google. Credentials are stored strictly in macOS Keychain.", "将打开默认浏览器完成 Google 授权，刷新令牌仅加密保存于 macOS 钥匙串中。", lang: lang),
                        buttonTitle: L10n.tr("Sign in with Google", "打开浏览器登录 Google", lang: lang),
                        isLoading: isOAuthLoading || store.isAddingAntigravityAccount, isSignedIn: false, signedInSummary: nil,
                        onStart: startAntigravityOAuth
                    )
                }.padding(18)
            }
            Rectangle().fill(palette.hairline).frame(height: 0.75)
            HStack {
                Spacer()
                secondaryActionButton(L10n.tr("Close", "关闭", lang: lang), action: onDismiss).keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 18).padding(.vertical, 12).background(palette.footerSurface)
        }
    }

    // MARK: - Step 2B: Provider Configuration Form

    private func configurationView(for preset: ProviderPresetDescriptor) -> some View {
        let localCopilot = (preset.kind == .copilot) ? cachedLocalCopilot : nil
        let existingPrimary = cachedExistingPrimary
        let existingSecondary = cachedExistingSecondary
        let trimmedSecret = primarySecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let isOAuthTab = (preset.credentialMode == .copilotAuth && selectedRegionID == "oauth")
            || (preset.credentialMode == .openRouterOAuth && selectedRegionID == "oauth")
            || preset.credentialMode == .codexOAuth || preset.credentialMode == .claudeOAuth
        let isLocalCopilotTab = (preset.credentialMode == .copilotAuth && selectedRegionID == "local")
        let isSignedIn = (!trimmedSecret.isEmpty && (oauthAcquiredSecret || preset.credentialMode == .codexOAuth || preset.credentialMode == .claudeOAuth))
            || (isEditing && existingPrimary && (editingConfig?.regionID ?? preset.defaultRegionID) == selectedRegionID)
        let showGetKeyButton = !isOAuthTab && !isLocalCopilotTab
        let submitEnabled = canSubmit(preset: preset, localCopilot: localCopilot, existingPrimary: existingPrimary, existingSecondary: existingSecondary)
        let zhipuOrgTrim = zhipuTeamOrg.trimmingCharacters(in: .whitespacesAndNewlines)
        let zhipuProjTrim = zhipuTeamProject.trimmingCharacters(in: .whitespacesAndNewlines)
        let zhipuHalfFilled = preset.supportsZhipuTeam && (zhipuOrgTrim.isEmpty != zhipuProjTrim.isEmpty)

        return VStack(alignment: .leading, spacing: 0) {
            step2Header(
                slug: preset.kind == .customHTTP ? (displayName.isEmpty ? "custom" : displayName) : preset.slug,
                title: preset.name(lang: lang), pill: preset.capability(lang: lang), note: preset.note(lang: lang),
                showBack: !isEditing, onBack: { cancelPendingTasks(); selectedKind = nil; testSnapshot = nil }
            ) {
                if showGetKeyButton, let urlStr = preset.resolvedKeysURL(regionID: selectedRegionID), let url = URL(string: urlStr) {
                    Button { NSWorkspace.shared.open(url) } label: {
                        HStack(spacing: 3) {
                            Text(L10n.tr("Get Key", "获取密钥", lang: lang)).font(.system(size: 11.5, weight: .medium))
                            Image(systemName: "arrow.up.right").font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundStyle(palette.accent).padding(.horizontal, 9).padding(.vertical, 4.5)
                        .background(RoundedRectangle(cornerRadius: 6.5, style: .continuous).fill(palette.accentSoft))
                    }.buttonStyle(.plain)
                }
            }

            Rectangle().fill(palette.hairline).frame(height: 0.75)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 12) {
                    if !preset.regions.isEmpty {
                        formField(label: preset.regionLabel(lang: lang)) {
                            if preset.regions.count <= 3 {
                                TokenBarSegmentedControl(
                                    options: preset.regions,
                                    selection: Binding(get: { preset.region(for: selectedRegionID) ?? preset.regions[0] }, set: { handleRegionChange($0.id, preset: preset) }),
                                    titleForOption: { $0.title(lang: lang) }, palette: palette, height: 29, horizontalPadding: 10, fontSize: 11.5
                                )
                            } else {
                                Picker("", selection: Binding(get: { selectedRegionID }, set: { handleRegionChange($0, preset: preset) })) {
                                    ForEach(preset.regions) { Text($0.title(lang: lang)).tag($0.id) }
                                }
                                .labelsHidden().pickerStyle(.menu).frame(maxWidth: 280, alignment: .leading)
                            }
                        }
                    }

                    if preset.requiresBaseURL {
                        HStack(alignment: .top, spacing: 10) {
                            formField(label: preset.kind == .customHTTP ? L10n.tr("Endpoint URL (supports {key})", "接口地址 (URL，支持 {key} 占位符)", lang: lang) : L10n.tr("Server Base URL", "中转站 / 面板地址 (Base URL)", lang: lang)) {
                                TextField(preset.baseURLPlaceholder, text: $endpointURL).textFieldStyle(.roundedBorder)
                            }
                            if preset.kind == .customHTTP {
                                formField(label: L10n.tr("Method", "方法", lang: lang)) {
                                    Picker("", selection: $httpMethod) { Text("GET").tag("GET"); Text("POST").tag("POST") }.labelsHidden().pickerStyle(.segmented).frame(width: 112)
                                }
                            }
                        }
                    }

                    credentialsSection(for: preset, localCopilot: localCopilot, isSignedIn: isSignedIn, existingPrimary: existingPrimary, existingSecondary: existingSecondary)

                    if preset.supportsBalancePath {
                        HStack(spacing: 10) {
                            formField(label: L10n.tr("Auth Header", "鉴权请求头", lang: lang)) { TextField("Authorization", text: $authHeaderName).textFieldStyle(.roundedBorder) }
                            formField(label: L10n.tr("Auth Prefix", "鉴权前缀", lang: lang)) { TextField("Bearer ", text: $authPrefix).textFieldStyle(.roundedBorder) }
                        }
                    }

                    if preset.supportsNewAPIUserHeader && selectedRegionID == "account" {
                        formField(label: L10n.tr("New-Api-User (User ID)", "New-Api-User（用户 ID）", lang: lang)) {
                            TextField(L10n.tr("Numeric user ID from personal settings", "中转站个人设置页显示的数字用户 ID", lang: lang), text: $newAPIUserID).textFieldStyle(.roundedBorder)
                        }
                    }

                    if preset.supportsZhipuTeam {
                        DisclosureGroup(isExpanded: $showTeamFields) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 10) {
                                    formField(label: L10n.tr("Organization ID", "团队 Organization ID", lang: lang)) { TextField("org_...", text: $zhipuTeamOrg).textFieldStyle(.roundedBorder) }
                                    formField(label: L10n.tr("Project ID", "项目 Project ID", lang: lang)) { TextField("proj_...", text: $zhipuTeamProject).textFieldStyle(.roundedBorder) }
                                }
                                if zhipuHalfFilled {
                                    Text(L10n.tr("Fill both Organization ID and Project ID, or leave both empty.", "Organization ID 与 Project ID 需同时填写，或同时留空。", lang: lang))
                                        .font(.system(size: 10.5)).foregroundStyle(palette.critInk)
                                }
                            }.padding(.top, 6)
                        } label: {
                            Text(L10n.tr("Team Plan Options (Optional)", "团队版 GLM Coding Plan 参数（可选）", lang: lang)).font(.system(size: 11.5, weight: .medium)).foregroundStyle(palette.secondaryInk)
                        }
                    }

                    if preset.supportsBalancePath {
                        formField(label: L10n.tr("BalancePath Expression (Optional)", "字段提取表达式（可选，balancePath 语法）", lang: lang)) {
                            TextField("$data.quota / 500000  |  5h: limits.used / limits.cap %; $credits", text: $balancePath).textFieldStyle(.roundedBorder)
                        }
                    }

                    HStack(spacing: 10) {
                        formField(label: L10n.tr("Display Name", "显示名称", lang: lang)) {
                            TextField(preset.name(lang: lang), text: $displayName).textFieldStyle(.roundedBorder)
                                .onChange(of: displayName) { _, val in
                                    if val != preset.name(lang: lang) && val != autoAssignedName && !val.isEmpty { userEditedName = true }
                                }
                        }
                        formField(label: L10n.tr("Account Label (Optional)", "账号备注（可选）", lang: lang)) {
                            TextField(L10n.tr("Masked by default; hidden in screenshots", "默认遮罩显示，导出截图时自动隐藏", lang: lang), text: $accountLabel).textFieldStyle(.roundedBorder)
                        }
                    }

                    if let result = testSnapshot { testResultCard(result) }
                }.padding(18)
            }

            Rectangle().fill(palette.hairline).frame(height: 0.75)

            HStack(spacing: 10) {
                Button { runConnectionTest(for: preset) } label: {
                    HStack(spacing: 5) {
                        if isTesting { ProgressView().controlSize(.small).scaleEffect(0.75) } else { Image(systemName: "bolt.horizontal.circle").font(.system(size: 12)) }
                        Text(isTesting ? L10n.tr("Testing…", "测试中…", lang: lang) : L10n.tr("Test Connection", "测试连接", lang: lang)).font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(submitEnabled && !isTesting ? palette.primaryInk : palette.secondaryInk)
                    .padding(.horizontal, 11).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(submitEnabled && !isTesting ? palette.cardSurface : palette.insetSurface))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))
                }.buttonStyle(.plain).disabled(isTesting || !submitEnabled)

                Spacer()
                secondaryActionButton(L10n.tr("Cancel", "取消", lang: lang), action: onDismiss).keyboardShortcut(.cancelAction)

                Button { submit(for: preset) } label: {
                    Text(isEditing ? L10n.tr("Save Changes", "保存修改", lang: lang) : L10n.tr("Add & Monitor", "添加并监控", lang: lang))
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(submitEnabled ? palette.accentOnFillInk : palette.secondaryInk)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(submitEnabled ? palette.accent : palette.insetSurface))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(submitEnabled ? Color.clear : palette.cardBorder, lineWidth: 1))
                }.buttonStyle(.plain).keyboardShortcut(.defaultAction).disabled(!submitEnabled)
            }.padding(.horizontal, 18).padding(.vertical, 12).background(palette.footerSurface)
        }
    }

    // MARK: - Credentials & Unified OAuth Cards

    @ViewBuilder
    private func credentialsSection(for preset: ProviderPresetDescriptor, localCopilot: LocalCopilotCredential?, isSignedIn: Bool, existingPrimary: Bool, existingSecondary: Bool) -> some View {
        let identity = oauthSignedInIdentity ?? (accountLabel.isEmpty ? nil : accountLabel)
        if preset.credentialMode == .copilotAuth && selectedRegionID == "oauth" {
            githubDeviceCard(for: preset, isSignedIn: isSignedIn, signedInUser: identity)
        } else if preset.credentialMode == .copilotAuth && selectedRegionID == "local" {
            localCopilotStatusCard(localCopilot)
        } else if preset.credentialMode == .openRouterOAuth && selectedRegionID == "oauth" {
            oauthBannerCard(
                icon: "key.radiowaves.forward.fill",
                title: L10n.tr("Authorize with OpenRouter (PKCE)", "使用 OpenRouter 浏览器一键授权", lang: lang),
                subtitle: L10n.tr("Opens openrouter.ai/auth in your browser and automatically receives a scoped API key into macOS Keychain.", "打开浏览器前往 openrouter.ai 授权，确认后自动回调并安全保存密钥至 macOS 钥匙串。", lang: lang),
                buttonTitle: L10n.tr("Sign in with OpenRouter", "使用 OpenRouter 登录授权", lang: lang),
                isLoading: isOAuthLoading, isSignedIn: isSignedIn,
                signedInSummary: L10n.tr("Authorized via OpenRouter OAuth", "已通过 OpenRouter OAuth 授权", lang: lang),
                onStart: { startOpenRouterOAuth(for: preset) }
            )
        } else if preset.credentialMode == .codexOAuth {
            oauthBannerCard(
                icon: "person.badge.key.fill",
                title: L10n.tr("Sign in with ChatGPT / OpenAI (PKCE)", "使用 ChatGPT / OpenAI 账号登录", lang: lang),
                subtitle: L10n.tr("Opens auth.openai.com in your browser (localhost:1455 callback) and stores OAuth + refresh tokens encrypted in macOS Keychain.", "打开浏览器完成 ChatGPT 登录（本地 1455 端口回调），令牌与刷新凭证加密保存于 macOS 钥匙串并自动续期。", lang: lang),
                buttonTitle: L10n.tr("Sign in with ChatGPT", "打开浏览器登录 ChatGPT", lang: lang),
                isLoading: isOAuthLoading, isSignedIn: isSignedIn,
                signedInSummary: L10n.tr("Signed in to ChatGPT" + (identity.map { " (\($0))" } ?? ""), "已登录 ChatGPT" + (identity.map { " (\($0))" } ?? ""), lang: lang),
                onStart: { startCodexOAuth(for: preset) }
            )
        } else if preset.credentialMode == .claudeOAuth {
            claudeOAuthCard(for: preset, isSignedIn: isSignedIn, signedInEmail: identity)
        } else {
            formField(label: preset.primaryKeyLabel(lang: lang)) {
                SecureField(existingPrimary ? L10n.tr("Saved in Keychain (leave blank to keep)", "钥匙串已保存（留空保持不变）", lang: lang) : preset.primaryKeyPlaceholder(lang: lang), text: $primarySecret)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: primarySecret) { _, _ in oauthAcquiredSecret = false }
            }
            if preset.credentialMode == .accessKeyPair, let secLabel = preset.secondaryKeyLabel(lang: lang) {
                formField(label: secLabel) {
                    SecureField(existingSecondary ? L10n.tr("Saved in Keychain (leave blank to keep)", "钥匙串已保存（留空保持不变）", lang: lang) : preset.secondaryKeyPlaceholder(lang: lang), text: $secondarySecret)
                        .textFieldStyle(.roundedBorder)
                }
            }
            HStack(spacing: 5) {
                Image(systemName: "lock.shield").font(.system(size: 10.5)).foregroundStyle(palette.accent)
                Text(L10n.tr("Stored strictly in macOS Keychain — never written to preferences or logs.", "密钥仅加密保存在 macOS 钥匙串中，绝不写入明文配置或日志。", lang: lang))
                    .font(.system(size: 10.5)).foregroundStyle(palette.secondaryInk)
            }
        }
    }

    private func oauthCardShell<Body: View>(icon: String, title: String, subtitle: String, isSignedIn: Bool, @ViewBuilder body: () -> Body) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isSignedIn ? "checkmark.seal.fill" : icon).font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isSignedIn ? palette.okInk : palette.accent).padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(palette.primaryInk)
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(palette.secondaryInk).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            body()
            if let err = oauthErrorMessage, !err.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(palette.critInk)
                    Text(err).font(.system(size: 11)).foregroundStyle(palette.critInk).textSelection(.enabled)
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(palette.critBg))
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(isSignedIn ? palette.okBg : palette.cardSurface))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(isSignedIn ? palette.okBar.opacity(0.35) : palette.cardBorder, lineWidth: 1))
    }

    private func oauthBannerCard(icon: String, title: String, subtitle: String, buttonTitle: String, isLoading: Bool, isSignedIn: Bool, signedInSummary: String?, onStart: @escaping () -> Void) -> some View {
        oauthCardShell(icon: icon, title: isSignedIn ? (signedInSummary ?? title) : title, subtitle: subtitle, isSignedIn: isSignedIn) {
            HStack(spacing: 8) {
                oauthStartButton(title: isLoading ? L10n.tr("Waiting for browser authorization…", "等待浏览器授权确认…", lang: lang) : (isSignedIn ? L10n.tr("Sign In Again", "重新授权登录", lang: lang) : buttonTitle), isLoading: isLoading, isSignedIn: isSignedIn, action: onStart)
                if isLoading { secondaryActionButton(L10n.tr("Cancel", "取消", lang: lang), action: cancelOAuthFlow) }
            }
        }
    }

    private func githubDeviceCard(for preset: ProviderPresetDescriptor, isSignedIn: Bool, signedInUser: String?) -> some View {
        let title = isSignedIn
            ? L10n.tr("Signed in to GitHub" + (signedInUser.map { " (@\($0))" } ?? ""), "已登录 GitHub" + (signedInUser.map { " (@\($0))" } ?? ""), lang: lang)
            : L10n.tr("Sign in with GitHub Device Flow", "使用 GitHub 设备码 OAuth 登录", lang: lang)
        return oauthCardShell(icon: "person.badge.key.fill", title: title, subtitle: L10n.tr("Authorize directly via github.com (or GitHub Enterprise) — no VS Code login or manual token needed.", "通过 github.com（或企业版 GHE）直接授权，无需先安装 VS Code 或手动找 Token。", lang: lang), isSignedIn: isSignedIn) {
            if !isOAuthLoading && copilotDevicePrompt == nil {
                formField(label: L10n.tr("GitHub Host (Optional, default github.com)", "GitHub 域名（可选，默认 github.com，企业版填 *.ghe.com）", lang: lang)) {
                    TextField("github.com", text: $copilotHost).textFieldStyle(.roundedBorder)
                }
            }
            if let prompt = copilotDevicePrompt {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Text(prompt.userCode).font(.system(size: 20, weight: .bold, design: .monospaced)).foregroundStyle(palette.primaryInk).tracking(1.5).textSelection(.enabled)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(palette.insetSurface))
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))
                        Button {
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(prompt.userCode, forType: .string); copilotCodeCopied = true
                            if let url = URL(string: prompt.verificationURI) { NSWorkspace.shared.open(url) }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: copilotCodeCopied ? "checkmark" : "doc.on.doc").font(.system(size: 11, weight: .semibold))
                                Text(L10n.tr("Copy Code & Open GitHub", "复制授权码并打开 GitHub", lang: lang)).font(.system(size: 11.5, weight: .semibold))
                            }.foregroundStyle(palette.accentOnFillInk).padding(.horizontal, 11).padding(.vertical, 6.5)
                                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(palette.accent))
                        }.buttonStyle(.plain)
                    }
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small).scaleEffect(0.7)
                        Text(L10n.tr("Paste the code at \(prompt.verificationURI) — Odo will detect completion automatically.", "请在 \(prompt.verificationURI) 粘贴上方授权码，确认后 Odo 将自动完成登录。", lang: lang))
                            .font(.system(size: 10.5)).foregroundStyle(palette.secondaryInk)
                    }
                }.padding(10).background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.accentSoft))
            }
            HStack(spacing: 8) {
                if copilotDevicePrompt == nil {
                    oauthStartButton(title: isSignedIn ? L10n.tr("Sign In Again", "重新授权登录", lang: lang) : L10n.tr("Sign in with GitHub", "使用 GitHub 登录", lang: lang), isLoading: isOAuthLoading, isSignedIn: isSignedIn) {
                        startGitHubCopilotOAuth(for: preset)
                    }
                }
                if isOAuthLoading || copilotDevicePrompt != nil { secondaryActionButton(L10n.tr("Cancel", "取消", lang: lang), action: cancelOAuthFlow) }
            }
        }
    }

    private func claudeOAuthCard(for preset: ProviderPresetDescriptor, isSignedIn: Bool, signedInEmail: String?) -> some View {
        let title = isSignedIn
            ? L10n.tr("Signed in to Claude" + (signedInEmail.map { " (\($0))" } ?? ""), "已登录 Claude" + (signedInEmail.map { " (\($0))" } ?? ""), lang: lang)
            : L10n.tr("Sign in with Claude OAuth (PKCE)", "使用 Claude OAuth 登录订阅账号", lang: lang)
        let codeEmpty = claudeCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return oauthCardShell(icon: "person.badge.key.fill", title: title, subtitle: L10n.tr("Step 1: Open Claude in your browser and approve access. Step 2: Copy the code shown on the page and paste it below.", "第 1 步：点击打开浏览器完成 Claude 授权；第 2 步：将页面显示的授权码粘贴到下方即可。", lang: lang), isSignedIn: isSignedIn) {
            oauthStartButton(title: claudeSession == nil ? L10n.tr("Open Claude Sign-In", "打开浏览器登录 Claude", lang: lang) : L10n.tr("Re-open Browser", "重新打开登录页", lang: lang), isLoading: false, isSignedIn: false, action: startClaudeOAuthBrowser)
            if claudeSession != nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr("Authorization Code (code#state)", "粘贴浏览器显示的授权码（code#state）", lang: lang)).font(.system(size: 11, weight: .medium)).foregroundStyle(palette.secondaryInk)
                    HStack(spacing: 8) {
                        TextField("abc123...#state...", text: $claudeCodeInput).textFieldStyle(.roundedBorder)
                        Button { completeClaudeOAuthExchange(for: preset) } label: {
                            HStack(spacing: 5) {
                                if isOAuthLoading { ProgressView().controlSize(.small).scaleEffect(0.75) }
                                Text(L10n.tr("Verify", "完成授权", lang: lang)).font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(codeEmpty || isOAuthLoading ? palette.secondaryInk : palette.accentOnFillInk)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(codeEmpty || isOAuthLoading ? palette.insetSurface : palette.accent))
                        }.buttonStyle(.plain).disabled(codeEmpty || isOAuthLoading)
                    }
                }.padding(10).background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.accentSoft))
            }
        }
    }

    private func oauthStartButton(title: String, isLoading: Bool, isSignedIn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isLoading { ProgressView().controlSize(.small).scaleEffect(0.75) }
                else { Image(systemName: isSignedIn ? "arrow.triangle.2.circlepath" : "safari").font(.system(size: 12, weight: .semibold)) }
                Text(title).font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(isLoading ? palette.secondaryInk : palette.accentOnFillInk)
            .padding(.horizontal, 13).padding(.vertical, 6.5)
            .background(RoundedRectangle(cornerRadius: 7.5, style: .continuous).fill(isLoading ? palette.insetSurface : palette.accent))
        }.buttonStyle(.plain).disabled(isLoading)
    }

    private func secondaryActionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(palette.primaryInk)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(palette.cardSurface))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))
        }.buttonStyle(.plain)
    }

    private func formField<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 11.5, weight: .medium)).foregroundStyle(palette.secondaryInk)
            content()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func localCopilotStatusCard(_ local: LocalCopilotCredential?) -> some View {
        HStack(spacing: 10) {
            Image(systemName: local != nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").font(.system(size: 15)).foregroundStyle(local != nil ? palette.okInk : palette.warnInk)
            VStack(alignment: .leading, spacing: 2) {
                Text(local != nil ? L10n.tr("Local GitHub Copilot login detected" + (local?.user.map { " (\($0))" } ?? ""), "已检测到本机 GitHub Copilot 登录" + (local?.user.map { " (\($0))" } ?? ""), lang: lang) : L10n.tr("No local Copilot config found", "未检测到本机 Copilot 登录文件", lang: lang))
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.primaryInk)
                Text(local != nil ? L10n.tr("Reads ~/.config/github-copilot directly — no separate token required.", "直接读取 ~/.config/github-copilot 登录态，无需手动填写 Token。", lang: lang) : L10n.tr("Sign in via VS Code / Neovim Copilot, or switch to GitHub OAuth Sign-In or Manual Token above.", "请先在 VS Code / Copilot 登录，或切换上方为「GitHub OAuth 登录」/「手动填写 Token」。", lang: lang))
                    .font(.system(size: 10.5)).foregroundStyle(palette.secondaryInk)
            }
            Spacer()
        }.padding(11).background(RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(local != nil ? palette.okBg : palette.warnBg))
    }

    private func testResultCard(_ snap: ExternalProviderSnapshot) -> some View {
        let isOK = (snap.errorMessage == nil || snap.errorMessage?.isEmpty == true) && !snap.metrics.isEmpty
        let mode = store.preferences.quotaMetricMode
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: isOK ? "checkmark.circle.fill" : "xmark.octagon.fill").font(.system(size: 12.5)).foregroundStyle(isOK ? palette.okInk : palette.critInk)
                Text(isOK ? L10n.tr("Connection verified", "连接测试成功", lang: lang) : L10n.tr("Connection failed", "连接测试失败", lang: lang)).font(.system(size: 12, weight: .semibold)).foregroundStyle(isOK ? palette.okInk : palette.critInk)
                if let plan = L10n.localizedPlanName(snap.planName, lang: lang), !plan.isEmpty, isOK { compactPlanPill(plan, palette: palette) }
                Spacer()
            }
            if let err = snap.errorMessage, !err.isEmpty {
                Text(err).font(.system(size: 11)).foregroundStyle(palette.critInk).textSelection(.enabled)
            } else if snap.metrics.isEmpty {
                Text(L10n.tr("No quota metrics returned by this endpoint.", "接口未返回可识别的额度数据。", lang: lang)).font(.system(size: 11)).foregroundStyle(palette.critInk)
            } else {
                ForEach(snap.metrics.prefix(4)) { m in
                    HStack(spacing: 6) {
                        Text(L10n.localizedWindowLabel(m.label, lang: lang)).font(.system(size: 11, weight: .medium)).foregroundStyle(palette.secondaryInk)
                        Spacer()
                        let val: String = {
                            if m.kind == .balance { return m.formattedValue ?? "—" }
                            if m.kind == .countQuota, let fmt = m.formattedValue, !fmt.isEmpty {
                                let reset = m.resetsAt.map { " · " + L10n.formatCountdown(to: $0, lang: lang) } ?? ""
                                return fmt + reset
                            }
                            let pctVal = (mode == .remaining ? m.remainingPercent : m.usedPercent).map { "\(Int($0.rounded()))%" } ?? "—"
                            let reset = m.resetsAt.map { " · " + L10n.formatCountdown(to: $0, lang: lang) } ?? ""
                            return mode == .remaining
                                ? L10n.tr("\(pctVal) left\(reset)", "剩余 \(pctVal)\(reset)", lang: lang)
                                : L10n.tr("\(pctVal) used\(reset)", "已用 \(pctVal)\(reset)", lang: lang)
                        }()
                        Text(val).font(.system(size: 11.5, weight: .semibold).monospacedDigit()).foregroundStyle(palette.primaryInk)
                    }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8.5, style: .continuous).fill(isOK ? palette.okBg : palette.critBg))
        .overlay(RoundedRectangle(cornerRadius: 8.5, style: .continuous).strokeBorder((isOK ? palette.okBar : palette.critBar).opacity(0.35), lineWidth: 1))
    }

    // MARK: - Form Defaults, Validation & OAuth Task Orchestration

    private func handleRegionChange(_ nextRegion: String, preset: ProviderPresetDescriptor) {
        guard nextRegion != selectedRegionID else { return }
        cancelPendingTasks()
        selectedRegionID = nextRegion
        testSnapshot = nil; oauthErrorMessage = nil
        if preset.credentialMode == .copilotAuth || preset.credentialMode == .openRouterOAuth {
            primarySecret = ""; oauthAcquiredSecret = false; oauthSignedInIdentity = nil
            if preset.credentialMode == .copilotAuth && nextRegion != "oauth" { endpointURL = "" }
        }
    }

    private func applyDefaults(for preset: ProviderPresetDescriptor, match: SmartPasteMatch?) {
        cancelPendingTasks()
        displayName = preset.kind == .customHTTP ? "" : preset.name(lang: lang); userEditedName = false
        autoAssignedName = displayName; autoAssignedAccount = ""
        selectedRegionID = (preset.kind == .openRouter && match?.detectedKey?.isEmpty == false) ? "apikey" : (match?.regionID ?? preset.defaultRegionID ?? "")
        endpointURL = match?.detectedURL ?? ""; httpMethod = "GET"; primarySecret = match?.detectedKey ?? ""; secondarySecret = ""
        accountLabel = ""; balancePath = ""; authHeaderName = "Authorization"; authPrefix = "Bearer "
        newAPIUserID = ""; zhipuTeamOrg = ""; zhipuTeamProject = ""; showTeamFields = false
        oauthSignedInIdentity = nil; oauthErrorMessage = nil; oauthAcquiredSecret = false
        copilotHost = "github.com"; copilotDevicePrompt = nil; claudeSession = nil; claudeCodeInput = ""
        cachedExistingPrimary = false; cachedExistingSecondary = false
        cachedLocalCopilot = (preset.kind == .copilot) ? ProviderPresetCatalog.readLocalCopilotCredential() : nil
    }

    private func loadFromExisting(_ cfg: CustomProviderConfig) {
        cancelPendingTasks()
        selectedKind = cfg.kind; displayName = cfg.displayName; userEditedName = true
        autoAssignedName = cfg.displayName; autoAssignedAccount = cfg.accountLabel ?? ""
        selectedRegionID = cfg.regionID ?? ProviderPresetCatalog.descriptor(for: cfg.kind)?.defaultRegionID ?? ""
        endpointURL = cfg.endpointURL ?? ""; httpMethod = cfg.httpMethod?.uppercased() == "POST" ? "POST" : "GET"
        primarySecret = ""; secondarySecret = ""; oauthAcquiredSecret = false
        accountLabel = cfg.accountLabel ?? ""; balancePath = cfg.balancePath ?? ""
        authHeaderName = cfg.authHeaderName ?? "Authorization"; authPrefix = cfg.authPrefix ?? "Bearer "
        newAPIUserID = cfg.safeExtraHeaders["New-Api-User"] ?? ""
        zhipuTeamOrg = cfg.safeExtraHeaders["Bigmodel-Organization"] ?? ""; zhipuTeamProject = cfg.safeExtraHeaders["Bigmodel-Project"] ?? ""
        showTeamFields = !zhipuTeamOrg.isEmpty || !zhipuTeamProject.isEmpty
        if cfg.kind == .copilot, let raw = cfg.endpointURL, let host = URL(string: raw)?.host?.lowercased(), host != "api.github.com" {
            copilotHost = host.hasPrefix("api.") ? String(host.dropFirst(4)) : host
        } else {
            copilotHost = "github.com"
        }
        cachedExistingPrimary = KeychainStore.hasSecret(account: cfg.keychainAccount)
        cachedExistingSecondary = KeychainStore.hasSecret(account: cfg.secondaryKeychainAccount)
        cachedLocalCopilot = (cfg.kind == .copilot) ? ProviderPresetCatalog.readLocalCopilotCredential() : nil
    }

    private func buildConfig(for preset: ProviderPresetDescriptor) -> CustomProviderConfig {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines), url = endpointURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = accountLabel.trimmingCharacters(in: .whitespacesAndNewlines), path = balancePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let region = selectedRegionID.isEmpty ? preset.defaultRegionID : selectedRegionID
        var headers: [String: String] = [:]
        let uid = newAPIUserID.trimmingCharacters(in: .whitespacesAndNewlines)
        if preset.supportsNewAPIUserHeader && selectedRegionID == "account" && !uid.isEmpty { headers["New-Api-User"] = uid }
        let org = zhipuTeamOrg.trimmingCharacters(in: .whitespacesAndNewlines), proj = zhipuTeamProject.trimmingCharacters(in: .whitespacesAndNewlines)
        if preset.supportsZhipuTeam && !org.isEmpty && !proj.isEmpty { headers["Bigmodel-Organization"] = org; headers["Bigmodel-Project"] = proj }
        let resolvedURL: String? = (preset.requiresBaseURL || preset.kind == .customHTTP || (preset.kind == .copilot && region == "oauth" && !url.isEmpty)) ? url : preset.resolvedEndpointURL(regionID: region, customURL: nil)
        return CustomProviderConfig(
            id: editingConfig?.id ?? UUID().uuidString, kind: preset.kind, displayName: name.isEmpty ? preset.name(lang: lang) : name,
            endpointURL: resolvedURL, accountLabel: label.isEmpty ? nil : label, isEnabled: editingConfig?.isEnabled ?? true,
            authHeaderName: preset.kind == .customHTTP ? authHeaderName.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
            authPrefix: preset.kind == .customHTTP ? authPrefix : nil, regionID: region,
            httpMethod: preset.kind == .customHTTP ? httpMethod : nil,
            balancePath: (preset.supportsBalancePath && !path.isEmpty) ? path : nil, extraHeaders: headers.isEmpty ? nil : headers
        )
    }

    private func validHTTPURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u = URL(string: trimmed),
              let scheme = u.scheme?.lowercased(), (scheme == "http" || scheme == "https"),
              let host = u.host, !host.isEmpty else { return nil }
        return u
    }

    private func canSubmit(preset: ProviderPresetDescriptor, localCopilot: LocalCopilotCredential?, existingPrimary: Bool, existingSecondary: Bool) -> Bool {
        guard !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || preset.kind != .customHTTP else { return false }
        let parsedURL = validHTTPURL(endpointURL)
        if preset.requiresBaseURL && parsedURL == nil { return false }
        if preset.supportsZhipuTeam {
            let orgEmpty = zhipuTeamOrg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let projEmpty = zhipuTeamProject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if orgEmpty != projEmpty { return false }
        }
        let sameEditAuthMode = isEditing && ((editingConfig?.regionID ?? preset.defaultRegionID) == selectedRegionID)
        let hasP = !primarySecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (sameEditAuthMode && existingPrimary)
        let hasS = !secondarySecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (isEditing && existingSecondary)
        switch preset.credentialMode {
        case .copilotAuth: return selectedRegionID == "local" ? localCopilot != nil : hasP
        case .openRouterOAuth, .codexOAuth, .claudeOAuth, .apiKey: return hasP
        case .accessKeyPair: return hasP && hasS
        case .optionalKey:
            let host = parsedURL?.host?.lowercased() ?? ""
            return hasP || ["localhost", "127.0.0.1", "::1"].contains(host)
        }
    }

    private func cancelOAuthFlow() {
        oauthTask?.cancel(); oauthTask = nil; isOAuthLoading = false; copilotDevicePrompt = nil
    }

    private func cancelPendingTasks() {
        cancelOAuthFlow()
        testTask?.cancel(); testTask = nil; isTesting = false
    }

    private func runOAuthTask(_ work: @escaping () async throws -> Void) {
        cancelOAuthFlow(); isOAuthLoading = true; oauthErrorMessage = nil
        oauthTask = Task {
            do { try await work() }
            catch is CancellationError {}
            catch {
                self.oauthErrorMessage = (error as? ProviderOAuthError)?.localizedMessage(lang: self.lang) ?? error.localizedDescription
            }
            self.isOAuthLoading = false
            self.copilotDevicePrompt = nil
        }
    }

    private func applySignedInIdentity(_ id: String?, namePrefix: String, customDisplayName: String? = nil) {
        guard let id, !id.isEmpty else { return }
        oauthSignedInIdentity = id
        if accountLabel.isEmpty || accountLabel == autoAssignedAccount {
            accountLabel = id; autoAssignedAccount = id
        }
        if !userEditedName || displayName == autoAssignedName {
            let nextName = customDisplayName ?? "\(namePrefix) (\(id))"
            autoAssignedName = nextName; displayName = nextName
        }
    }

    private func startAntigravityOAuth() {
        let alias = antigravityAlias.trimmingCharacters(in: .whitespacesAndNewlines)
        runOAuthTask {
            let res = await self.store.addAntigravityAccountInteractive(alias: alias.isEmpty ? nil : alias)
            guard !Task.isCancelled else { return }
            if res.ok { self.onDismiss() } else { self.oauthErrorMessage = res.message }
        }
    }

    private func startGitHubCopilotOAuth(for preset: ProviderPresetDescriptor) {
        let host = GitHubCopilotOAuthClient.normalizeHost(copilotHost); copilotCodeCopied = false
        runOAuthTask {
            let prompt = try await GitHubCopilotOAuthClient.requestDeviceCode(host: host)
            guard !Task.isCancelled else { return }
            self.copilotDevicePrompt = prompt
            let res = try await GitHubCopilotOAuthClient.pollForAccessToken(prompt: prompt)
            guard !Task.isCancelled else { return }
            self.primarySecret = res.accessToken; self.oauthAcquiredSecret = true
            if let user = res.username, !user.isEmpty { self.applySignedInIdentity(user, namePrefix: "Copilot", customDisplayName: "Copilot (@\(user))") }
            else { self.oauthSignedInIdentity = res.host }
            self.endpointURL = res.host != "github.com" ? "https://api.\(res.host)/copilot_internal/user" : ""
            self.runConnectionTest(for: preset)
        }
    }

    private func startOpenRouterOAuth(for preset: ProviderPresetDescriptor) {
        runOAuthTask {
            let key = try await OpenRouterOAuthClient.signIn { url in DispatchQueue.main.async { NSWorkspace.shared.open(url) } }
            guard !Task.isCancelled else { return }
            self.primarySecret = key; self.oauthAcquiredSecret = true; self.oauthSignedInIdentity = "OpenRouter"
            self.runConnectionTest(for: preset)
        }
    }

    private func startCodexOAuth(for preset: ProviderPresetDescriptor) {
        runOAuthTask {
            let bundle = try await CodexOAuthClient.signIn { url in DispatchQueue.main.async { NSWorkspace.shared.open(url) } }
            guard !Task.isCancelled else { return }
            guard let encoded = bundle.encodeToKeychainString() else {
                throw ProviderOAuthError.failed(L10n.tr("Failed to encode OAuth token bundle.", "OAuth 令牌编码失败。", lang: self.lang))
            }
            self.primarySecret = encoded; self.oauthAcquiredSecret = true; self.applySignedInIdentity(bundle.email, namePrefix: "ChatGPT")
            self.runConnectionTest(for: preset)
        }
    }

    private func startClaudeOAuthBrowser() {
        oauthErrorMessage = nil
        do { let s = try ClaudeOAuthClient.beginSignIn(); claudeSession = s; NSWorkspace.shared.open(s.authURL) }
        catch { oauthErrorMessage = (error as? ProviderOAuthError)?.localizedMessage(lang: lang) ?? error.localizedDescription }
    }

    private func completeClaudeOAuthExchange(for preset: ProviderPresetDescriptor) {
        guard let session = claudeSession else { return }
        let code = claudeCodeInput
        runOAuthTask {
            let bundle = try await ClaudeOAuthClient.exchangeCode(rawCodeInput: code, sessionState: session)
            guard !Task.isCancelled else { return }
            guard let encoded = bundle.encodeToKeychainString() else {
                throw ProviderOAuthError.failed(L10n.tr("Failed to encode OAuth token bundle.", "OAuth 令牌编码失败。", lang: self.lang))
            }
            self.primarySecret = encoded; self.oauthAcquiredSecret = true; self.claudeSession = nil; self.claudeCodeInput = ""
            self.applySignedInIdentity(bundle.email, namePrefix: "Claude")
            self.runConnectionTest(for: preset)
        }
    }

    private func runConnectionTest(for preset: ProviderPresetDescriptor) {
        testTask?.cancel()
        let cfg = buildConfig(for: preset), expectedKind = preset.kind
        let fallbackToKeychain = isEditing && !(preset.credentialMode == .copilotAuth && selectedRegionID == "local")
        isTesting = true; testSnapshot = nil
        testTask = Task {
            let res = await store.testCustomProvider(config: cfg, primarySecret: primarySecret, secondarySecret: secondarySecret, fallbackToExistingKeychain: fallbackToKeychain)
            guard !Task.isCancelled, self.selectedKind == expectedKind else { return }
            self.testSnapshot = res
            self.isTesting = false
        }
    }

    private func submit(for preset: ProviderPresetDescriptor) {
        let switchingCopilotToLocal = (preset.credentialMode == .copilotAuth && selectedRegionID == "local")
        store.addCustomProvider(
            config: buildConfig(for: preset),
            apiKey: switchingCopilotToLocal ? "" : primarySecret,
            secondarySecret: preset.credentialMode == .accessKeyPair ? secondarySecret : nil,
            preserveExistingSecretsWhenEmpty: isEditing && !switchingCopilotToLocal
        )
        onDismiss()
    }
}

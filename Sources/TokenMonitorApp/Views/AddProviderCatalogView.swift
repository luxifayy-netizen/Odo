// INPUT: ProviderPresetCatalog, configured provider slugs, search/smart-paste binding, TokenBarPalette, AppLanguage, and preset selection callbacks.
// OUTPUT: Step 1 3-column categorized provider picker grid with search bar, smart URL/key paste banner, and unified CatalogTile cards.
// POS: Provider catalog picker subview in Sources/TokenMonitorApp/Views/AddProviderCatalogView.swift.

import SwiftUI
import TokenMonitorCore

struct AddProviderCatalogView: View {
    @Binding var searchText: String
    let configuredSlugs: Set<String>
    let hasAntigravityAccount: Bool
    let palette: TokenBarPalette
    let lang: AppLanguage
    let onSelectPreset: (ProviderPresetDescriptor, SmartPasteMatch?) -> Void
    let onSelectAntigravityOAuth: () -> Void
    let onDismiss: () -> Void

    private func matchesAntigravity(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return true }
        let terms = ["antigravity", "google", "gemini", "agy", "oauth", "login", "谷歌", "多账号", "登录"]
        return terms.contains { $0.contains(q) } || q.hasPrefix("antigravity") || q.hasPrefix("agy")
    }

    var body: some View {
        let smartMatch = ProviderPresetCatalog.detectFromPastedText(searchText)
        let query = smartMatch != nil ? "" : searchText
        let showAntigravity = matchesAntigravity(query)
        let visibleCategories = ProviderPresetCategory.allCases.compactMap { cat -> (ProviderPresetCategory, [ProviderPresetDescriptor])? in
            let items = ProviderPresetCatalog.presets(in: cat, matching: query)
            return (cat == .oauthSignIn && showAntigravity) || !items.isEmpty ? (cat, items) : nil
        }

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(L10n.tr("Add Provider", "添加服务商", lang: lang)).font(.system(size: 15, weight: .semibold)).foregroundStyle(palette.primaryInk)
                compactPlanPill(L10n.tr("\(ProviderPresetCatalog.allPresets.count + 1) supported", "支持 \(ProviderPresetCatalog.allPresets.count + 1) 种", lang: lang), palette: palette)
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.secondaryInk)
                        .frame(width: 24, height: 24).background(Circle().fill(palette.insetSurface))
                }.buttonStyle(.plain).keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 10)

            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(palette.tertiaryInk)
                    TextField(L10n.tr("Search providers, or paste URL / API key…", "查找服务商，或直接粘贴地址 / API 密钥…", lang: lang), text: $searchText)
                        .textFieldStyle(.plain).font(.system(size: 12.5)).foregroundStyle(palette.primaryInk)
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(palette.tertiaryInk) }.buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10).frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.cardSurface))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.cardBorder, lineWidth: 1))

                Button {
                    if let custom = ProviderPresetCatalog.descriptor(for: .customHTTP) { onSelectPreset(custom, nil) }
                } label: {
                    HStack(spacing: 5) {
                        TokenBarIcon(.plus, palette: palette, tone: .accent, size: 12)
                        Text(L10n.tr("Custom HTTP", "自定义 HTTP 服务商", lang: lang)).font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(palette.accent).padding(.horizontal, 11).frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.accentSoft))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.accent.opacity(0.25), lineWidth: 1))
                }.buttonStyle(.plain)
            }
            .padding(.horizontal, 18).padding(.bottom, 10)

            if let match = smartMatch, let preset = ProviderPresetCatalog.descriptor(for: match.kind) {
                Button { onSelectPreset(preset, match) } label: {
                    HStack(spacing: 9) {
                        ProviderIconTile(slug: preset.slug, level: .unknown, palette: palette, tileSize: 24, iconSize: 13)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(L10n.tr("Detected \(preset.name(lang: lang))", "已自动识别：\(preset.name(lang: lang))", lang: lang))
                                .font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.primaryInk)
                            Text(L10n.tr("Click to configure with your pasted credentials", "点击一键带入已粘贴的地址 / 密钥继续配置", lang: lang))
                                .font(.system(size: 10.5)).foregroundStyle(palette.secondaryInk)
                        }
                        Spacer()
                        Text(L10n.tr("Configure →", "去配置 →", lang: lang)).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(palette.accent)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.accentSoft))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(palette.accent.opacity(0.32), lineWidth: 1))
                }
                .buttonStyle(.plain).padding(.horizontal, 18).padding(.bottom, 10)
            }

            Rectangle().fill(palette.hairline).frame(height: 0.75)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 12) {
                    if visibleCategories.isEmpty {
                        VStack(spacing: 8) {
                            Text(L10n.tr("No matching preset found", "未找到匹配的内置服务商", lang: lang))
                                .font(.system(size: 13, weight: .medium)).foregroundStyle(palette.primaryInk)
                            Button {
                                if let custom = ProviderPresetCatalog.descriptor(for: .customHTTP) { onSelectPreset(custom, nil) }
                            } label: {
                                Text(L10n.tr("Add as Custom HTTP Provider", "作为自定义 HTTP 服务商添加", lang: lang))
                                    .font(.system(size: 12, weight: .medium)).foregroundStyle(palette.accent)
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(palette.accentSoft))
                            }.buttonStyle(.plain)
                        }.frame(maxWidth: .infinity).padding(.vertical, 36)
                    } else {
                        let cols = Array(repeating: GridItem(.flexible(), spacing: 7), count: 3)
                        ForEach(visibleCategories, id: \.0.id) { category, items in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(category.title(lang: lang)).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(palette.primaryInk)
                                    Text(category.subtitle(lang: lang)).font(.system(size: 11)).foregroundStyle(palette.tertiaryInk).lineLimit(1)
                                }.padding(.leading, 2)

                                LazyVGrid(columns: cols, spacing: 7) {
                                    if category == .oauthSignIn && showAntigravity {
                                        CatalogTile(slug: "antigravity", name: "Antigravity", capability: L10n.tr("Google OAuth · Pool", "Google OAuth · 多账号", lang: lang), isAdded: hasAntigravityAccount, palette: palette, action: onSelectAntigravityOAuth)
                                    }
                                    ForEach(items) { preset in
                                        CatalogTile(slug: preset.slug, name: preset.name(lang: lang), capability: preset.capability(lang: lang), isAdded: configuredSlugs.contains(preset.slug), palette: palette) {
                                            onSelectPreset(preset, nil)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 13)
            }
        }
    }
}

private struct CatalogTile: View {
    let slug, name, capability: String
    let isAdded: Bool
    let palette: TokenBarPalette
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                ProviderIconTile(slug: slug, level: .unknown, palette: palette, tileSize: 28, iconSize: 15)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(name).font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.primaryInk).lineLimit(1).truncationMode(.tail)
                        if isAdded { Circle().fill(ThemeTokens.activeAccountDot).frame(width: 5.5, height: 5.5) }
                    }
                    Text(capability).font(.system(size: 10)).foregroundStyle(palette.secondaryInk).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8.5).padding(.vertical, 6.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hovered ? palette.cardElevated : palette.cardSurface))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(hovered ? palette.cardBorderHover : palette.cardBorder, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

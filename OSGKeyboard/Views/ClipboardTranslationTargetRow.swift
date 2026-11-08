// ClipboardTranslationTargetRow.swift
// OSGKeyboard · Main App
//
// Target-language picker shown inside the Translate skill's detail page.
// It owns the clipboard translation target, which is independent from the
// dictation "润色后翻译" setting: changing one never touches the other.
//
// Until the user picks a language the stored value stays `auto` and the row
// displays the device-language default (中文系统 → English, English 系统 → 简体中文).
// There is no "off" choice — a user who does not want the skill uninstalls it.

import OSGKeyboardShared
import SwiftUI

struct ClipboardTranslationTargetRow: View {
    @Environment(\.themePalette) private var palette: ThemePalette
    @ObservedObject var config: ProviderConfig

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack {
                Text(AppL10n.string("skills.translate.target.title"))
                    .font(TypeStyle.body)
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Menu {
                    Picker("", selection: selection) {
                        ForEach(TranslationLanguageCatalog.clipboardTargetChoices()) { language in
                            Text(language.nativeName).tag(language.id)
                        }
                    }
                    .labelsHidden()
                } label: {
                    HStack(spacing: 6) {
                        Text(currentLabel)
                            .font(TypeStyle.body)
                            .foregroundStyle(palette.textPrimary)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(palette.textTertiary)
                    }
                }
            }
            .settingsListRow()
            .surfaceCard()

            // Explains both directions so the single setting is not misread as
            // "everything is translated into this language".
            Text(AppL10n.string("skills.translate.target.footer"))
                .font(TypeStyle.caption)
                .foregroundStyle(palette.textTertiary)
                .padding(.horizontal, Spacing.xs)
        }
    }

    /// Reads the resolved language so the default is visible while the stored
    /// value is still `auto`; writing stores an explicit choice.
    private var selection: Binding<String> {
        Binding(
            get: { config.resolvedClipboardTranslationTargetLocaleId },
            set: { config.clipboardTranslationTargetLocaleId = $0 }
        )
    }

    private var currentLabel: String {
        TranslationLanguageCatalog.resolve(config.resolvedClipboardTranslationTargetLocaleId).nativeName
    }
}

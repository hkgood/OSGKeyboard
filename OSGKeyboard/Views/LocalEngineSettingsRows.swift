// LocalEngineSettingsRows.swift
// OSGKeyboard · Main App
//
// "Local engine" block for the settings card.
//
// - On-device ASR is fixed at iOS 26 `SpeechAnalyzer` +
//   `DictationTranscriber` (nothing to download).
// - Post-ASR polish uses the LLM provider / API key configured in Settings.

import OSGKeyboardHostSupport
import OSGKeyboardShared
import SwiftUI

// MARK: - Local models group

struct LocalModelsGroup: View {
    @Environment(\.themePalette) private var palette: ThemePalette
    @AppStorage(ASRServiceFactory.applePersonalHotwordsKey) private var personalHotwords = false

    @ObservedObject var config: ProviderConfig

    var body: some View {
        VStack(spacing: 0) {
            speechRow
            Divider().background(palette.divider)
            Toggle(isOn: $personalHotwords) {
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    Text(AppL10n.string("settings.localModels.personalHotwords.title"))
                        .font(TypeStyle.body)
                        .foregroundStyle(palette.textPrimary)
                    Text(AppL10n.string("settings.localModels.personalHotwords.subtitle"))
                        .font(TypeStyle.caption2)
                        .foregroundStyle(palette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(palette.accent)
            .settingsListRow()
            Divider().background(palette.divider)
            polishRow
#if DEBUG
            Divider().background(palette.divider)
            customLanguageModelDiagnosticRow
#endif
        }
        .surfaceCard()
    }

    // MARK: Speech row

    private var speechRow: some View {
        HStack(spacing: Spacing.xs) {
            Text(AppL10n.string("settings.localModels.speechRole"))
                .font(TypeStyle.body)
                .foregroundStyle(palette.textPrimary)
            Spacer(minLength: Spacing.xs)
            engineBadge("settings.localModels.speechEngine")
        }
        .settingsListRow()
    }

    // MARK: Polish row

    /// Local ASR still works without a key; polish requires the Settings LLM key.
    private var polishRow: some View {
        HStack(spacing: Spacing.xs) {
            Text(AppL10n.string("settings.localModels.polishRole"))
                .font(TypeStyle.body)
                .foregroundStyle(palette.textPrimary)
            Spacer(minLength: Spacing.xs)
            if config.isPolishConfigured {
                engineBadge(
                    Text(LLMProvider.provider(id: config.providerId).name)
                )
            } else {
                Text(AppL10n.string("settings.localModels.polishNeedsKey"))
                    .font(TypeStyle.caption)
                    .foregroundStyle(palette.warning)
            }
        }
        .settingsListRow()
    }

    // MARK: Custom language model diagnostic row (DEBUG builds only)

#if DEBUG
    private var customLanguageModelDiagnosticRow: some View {
        Toggle(isOn: $config.localASRCustomLanguageModelEnabled) {
            VStack(alignment: .leading, spacing: Spacing.xxs) {
                Text(AppL10n.string("settings.localModels.customLM.title"))
                    .font(TypeStyle.body)
                    .foregroundStyle(palette.textPrimary)
                Text(AppL10n.string("settings.localModels.customLM.subtitle"))
                    .font(TypeStyle.caption2)
                    .foregroundStyle(palette.textTertiary)
            }
        }
        .tint(palette.accent)
        .settingsListRow()
    }
#endif

    // MARK: Helpers

    /// Accent badge naming the engine that backs each local-mode row
    /// (e.g. "Apple iOS Speech" for ASR).
    private func engineBadge(_ labelKey: String) -> some View {
        engineBadge(Text(AppL10n.string(labelKey)))
    }

    private func engineBadge(_ label: Text) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark.circle.fill")
                .font(TypeStyle.caption.weight(.semibold))
            label
                .font(TypeStyle.caption)
        }
        .foregroundStyle(palette.accent)
    }
}

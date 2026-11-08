// AIKeyboardView.swift
// OSGKeyboard · Keyboard Extension
//
// Unified assistant surface: tap for ordinary dictation, hold for AI, and use
// the same idle layout for hotwords, clipboard skills, editing, and Send.

import OSGKeyboardShared
import SwiftUI
import UIKit

struct AIKeyboardView: View {
    private enum Layout {
        static let topBarHeight: CGFloat = 44
        static let primaryHeight: CGFloat = 60
        static let primaryWidth: CGFloat = 156
        static let compactPrimaryHeight: CGFloat = 56
        static let compactPrimaryWidth: CGFloat = 148
        static let secondaryHeight: CGFloat = 52
        static let fieldActionWidth: CGFloat = 132
        static let compactIPadFieldActionWidth: CGFloat = 112
        static let circleSize: CGFloat = 48
        static let compactIPadCircleSize: CGFloat = 44
        static let sideButtonEdgeInset: CGFloat = 8
        static let actionClusterMaxWidth: CGFloat = 430
        static let surfaceVerticalPadding: CGFloat = 4
        /// The 3-line live transcript plus a little air above and below it.
        static let minimumContextHeight: CGFloat = statusViewportHeight + 12
        static let hotwordHeight: CGFloat = 28
        static let hotwordMaxWidth: CGFloat = 180
        static let skillTipMaxWidth: CGFloat = 300
        /// The 30 pt tab sits inside a 44 pt top bar. Half of its bottom inset
        /// belongs visually to the label-to-tab gap, so compensate by 3.5 pt.
        static let contextVisualOffset: CGFloat = -3.5
        static let carouselInterval: TimeInterval = 4
        static let statusViewportHeight = UIFont.systemFont(ofSize: 15).lineHeight * 3
    }

    private struct SemanticBadgeContent {
        let intentKey: String?
        let domainKey: String?

        var text: String {
            [intentKey, domainKey]
                .compactMap { $0 }
                .map { ExtL10n.string($0) }
                .joined(separator: " · ")
        }
    }

    #if DEBUG
    /// Top-bar skill capsules for `--ai-skills-demo` / harness / demo recordings.
    /// Nil keeps production clipboard-window gating.
    static var debugPreviewSkills: [AIClipboardSkill]?
    /// Deterministic intent/domain labels for the assistant UI harness.
    static var debugPreviewSemanticBadgeKeys: (intent: String?, domain: String?)?
    /// Keeps the deterministic UI harness on the tappable idle hint.
    static var debugSkipsLongPressCoach = false
    /// Prevents deterministic feedback previews from expiring mid-assertion.
    static var debugKeepsSkillTip = false
    #endif

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var state: KeyboardState
    @ObservedObject var typing: TypingSessionController
    @ObservedObject private var clipboardHistory = ClipboardHistoryStore.shared
    @ObservedObject private var semanticRanking = ClipboardSemanticRankingStore.shared
    let onInsert: (String) -> Void

    @AppStorage("keyboard.assistant.longPressCoachCount")
    private var longPressCoachCount = 0
    @State private var showsLongPressCoach = false
    @State private var currentHint: AIHintCard?
    @State private var hintOpacity: Double = 1
    @State private var carouselBag = AIHintCarouselBag()
    @State private var poolCards: [AIHintCard] = []
    @State private var debugSkillsDismissed = false
    @State private var micLongPressConsumed = false
    @State private var micIsHoldingForAI = false
    @State private var fieldActionConfirmationVisible = false

    private var palette: ThemePalette {
        colorScheme == .dark ? Palette.dark : Palette.light
    }

    var body: some View {
        Group {
            if state.editSession.isActive {
                LastInputEditView(state: state)
            } else if state.aiSession.canSelectReplyVariant {
                replyVariantsSurface
            } else if state.aiSession.canInsert {
                pendingAnswerSurface
            } else {
                assistantSurface
            }
        }
        .overlay(alignment: .topLeading) {
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityIdentifier("assistant.surface")
                .accessibilityLabel(ExtL10n.text("keyboard.tab.ai"))
                .allowsHitTesting(false)
        }
        .environment(\.themePalette, palette)
        .onAppear {
            resetCarousel()
            if shouldShowLongPressCoach, longPressCoachCount < 3 {
                showsLongPressCoach = true
                longPressCoachCount += 1
            }
        }
        .onChange(of: state.aiSession.phase) { _, phase in
            if phase == .idle || phase == .failed || phase == .inserted || phase == .sent {
                resetCarousel()
            }
        }
        .onChange(of: state.clipboardHistoryEnabled) { _, _ in resetCarousel() }
        .onChange(of: clipboardHistory.entries.first?.id) { _, _ in
            state.dismissedClipboardSkillEntryID = nil
            debugSkillsDismissed = false
            resetCarousel()
        }
        .onChange(of: state.clipboardSkillCatalog) { _, _ in
            resetCarousel()
        }
        .onChange(of: state.skillTipText) { _, tip in
            guard let tip, !tip.isEmpty else { return }
            #if DEBUG
            guard !Self.debugKeepsSkillTip else { return }
            #endif
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(2_800))
                if state.skillTipText == tip {
                    state.skillTipText = nil
                }
            }
        }
        .animation(Motion.soft, value: state.skillTipText)
        .onReceive(
            Timer.publish(every: Layout.carouselInterval, on: .main, in: .common).autoconnect()
        ) { _ in
            guard assistantIsResting else { return }
            reloadHintPool(resetBag: false)
            guard !showsLongPressCoach else { return }
            if reduceMotion, let hint = currentHint,
               poolCards.contains(where: { $0.id == hint.id }) {
                return
            }
            showNextHint(animated: !reduceMotion)
        }
    }

    private var shouldShowLongPressCoach: Bool {
        #if DEBUG
        return !Self.debugSkipsLongPressCoach
        #else
        return true
        #endif
    }

    private var assistantSurface: some View {
        VStack(spacing: 0) {
            topBar.frame(height: Layout.topBarHeight)
            // This flexible slot is exactly the gap between the top tabs and
            // microphone. Centering its content guarantees equal whitespace
            // above and below labels on both phone and iPad heights.
            contextArea
                .frame(maxHeight: .infinity)
                .offset(y: Layout.contextVisualOffset)
            primaryActionRow.frame(height: primaryRowHeight)
            Color.clear.frame(height: primaryToSecondaryGap)
            if state.usesVoiceKeyRow {
                voiceKeyRow.frame(height: voiceKeyRowHeight)
            } else {
                secondaryActionRow.frame(height: Layout.secondaryHeight)
            }
        }
        .padding(.vertical, Layout.surfaceVerticalPadding)
        .padding(.horizontal, KeyboardChromeLayout.horizontalInset)
        .frame(maxWidth: voiceContentWidthCap)
        .frame(maxWidth: .infinity)
        .frame(height: resolvedHeight)
    }

    private var pendingAnswerSurface: some View {
        VStack(spacing: 0) {
            topBar.frame(height: Layout.topBarHeight)
            if state.autoResultReadOnly {
                // Auto-translate / email-reply stay staged: the result is shown,
                // and lands in the field via the labeled liquid-glass button.
                ScrollView(.vertical) {
                    Text(state.aiSession.answer?.text ?? "")
                        .font(TypeStyle.body)
                        .foregroundStyle(palette.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(.horizontal, Spacing.md)
                        .padding(.vertical, Spacing.sm)
                }
                .scrollIndicators(.visible)

                Button(action: state.confirmPendingAIAnswer) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.to.line")
                            .font(TypeStyle.body.weight(.semibold))
                        ExtL10n.text(state.autoResultInsertLabelKey)
                            .font(TypeStyle.body.weight(.semibold))
                    }
                    .foregroundStyle(palette.textPrimary)
                    .padding(.horizontal, 22)
                    .frame(height: 44)
                    .glassEffect(.regular.interactive(), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("assistant.autoResult.insert")
                .frame(height: 55)
                .accessibilityLabel(ExtL10n.text(state.autoResultInsertLabelKey))
            } else {
                // A single reply is one tappable liquid-glass card — same style
                // as the multi-variant cards; tapping it inserts.
                ScrollView(.vertical) {
                    pendingAnswerCard
                        .padding(.horizontal, Spacing.xs)
                        .padding(.vertical, Spacing.xs)
                }
                .scrollIndicators(.visible)
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .padding(.vertical, Layout.surfaceVerticalPadding)
        .padding(.horizontal, KeyboardChromeLayout.horizontalInset)
        .frame(maxWidth: voiceContentWidthCap)
        .frame(maxWidth: .infinity)
        .frame(height: resolvedHeight)
    }

    private var pendingAnswerCard: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.medium)
        return Button(action: state.confirmPendingAIAnswer) {
            HStack(alignment: .top, spacing: Spacing.sm) {
                Text(state.aiSession.answer?.text ?? "")
                    .font(TypeStyle.body)
                    .foregroundStyle(palette.textPrimary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.down.to.line")
                    .font(TypeStyle.body.weight(.semibold))
                    .foregroundStyle(palette.textSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Spacing.sm)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(shape)
            .glassEffect(
                .regular
                    .tint(palette.textPrimary.opacity(0.04))
                    .interactive(),
                in: shape
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("assistant.pending.insert")
        .accessibilityLabel(Text(state.aiSession.answer?.text ?? ""))
        .accessibilityHint(ExtL10n.text("keyboard.assistant.insertPending"))
    }

    private var replyVariantsSurface: some View {
        VStack(spacing: 0) {
            topBar.frame(height: Layout.topBarHeight)
            ScrollView(.vertical) {
                LazyVStack(spacing: Spacing.xs) {
                    ForEach(state.aiSession.replyVariants) { variant in
                        replyVariantButton(variant)
                    }
                }
                .padding(.horizontal, Spacing.xs)
                .padding(.vertical, Spacing.xs)
            }
            .scrollIndicators(.visible)
            .scrollBounceBehavior(.basedOnSize)
            .accessibilityIdentifier("assistant.replyVariants")
        }
        .padding(.vertical, Layout.surfaceVerticalPadding)
        .padding(.horizontal, KeyboardChromeLayout.horizontalInset)
        .frame(maxWidth: voiceContentWidthCap)
        .frame(maxWidth: .infinity)
        .frame(height: resolvedHeight)
    }

    private func replyVariantButton(_ variant: AIReplyVariant) -> some View {
        let title = ExtL10n.string(variant.kind.titleKey)
        let shape = RoundedRectangle(cornerRadius: Radius.medium)
        return Button {
            state.selectAIReplyVariant(variant.id)
        } label: {
            HStack(alignment: .top, spacing: Spacing.sm) {
                Image(
                    systemName: variant.kind.usesEmotionIcon
                        ? variant.emotion.systemImage(fallback: variant.kind)
                        : variant.kind.systemImage
                )
                    .resizable()
                    .scaledToFit()
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(palette.textPrimary)
                    .frame(width: 17, height: 17)
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(TypeStyle.caption)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                    Text(variant.text)
                        .font(TypeStyle.body)
                        .foregroundStyle(palette.textPrimary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, Spacing.sm)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(shape)
            .glassEffect(
                .regular
                    .tint(palette.textPrimary.opacity(0.04))
                    .interactive(),
                in: shape
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("assistant.replyVariant.\(variant.kind.rawValue)")
        .accessibilityLabel(Text("\(title), \(variant.text)"))
        .accessibilityHint(ExtL10n.text("keyboard.ai.replyVariant.insertHint"))
    }

    private var resolvedHeight: CGFloat {
        TypingSurfaceMetrics.contentHeight(
            isIPad: state.usesIPadLayoutMetrics,
            width: state.layoutWidth,
            isExpandedPhone: state.usesExpandedPhoneLayoutMetrics,
            isCompactHeightPhone: state.usesCompactHeightPhoneLayoutMetrics
        )
    }

    private var primaryRowHeight: CGFloat {
        state.usesCompactHeightPhoneLayoutMetrics ? Layout.compactPrimaryHeight : Layout.primaryHeight
    }

    /// Gap below the mic. The context slot above it is flexible, so whatever
    /// this gap doesn't take piles up there; `VoiceMicPlacement` splits the
    /// free height so the mic sits centred on every shell height.
    private var primaryToSecondaryGap: CGFloat {
        let bottomRow = state.usesVoiceKeyRow ? voiceKeyRowHeight : Layout.secondaryHeight
        let contextAndGap = resolvedHeight
            - 2 * Layout.surfaceVerticalPadding
            - Layout.topBarHeight
            - primaryRowHeight
            - bottomRow
        let context = VoiceMicPlacement.contextHeight(
            contextAndGap: contextAndGap,
            bottomRowHeight: bottomRow,
            minimumContextHeight: Layout.minimumContextHeight
        )
        return max(0, contextAndGap - context)
    }

    private var voiceContentWidthCap: CGFloat {
        KeyboardChromeLayout.voiceContentWidthCap(usesVoiceKeyRow: state.usesVoiceKeyRow)
    }

    /// Same height as the typing bottom row so the two rows coincide.
    private var voiceKeyRowHeight: CGFloat {
        TypingSurfaceMetrics.metrics(
            isIPad: state.usesIPadLayoutMetrics,
            width: state.layoutWidth,
            isExpandedPhone: state.usesExpandedPhoneLayoutMetrics,
            isCompactHeightPhone: state.usesCompactHeightPhoneLayoutMetrics
        ).bottomRowHeight
    }

    // MARK: - Top bar

    @ViewBuilder
    private var topBar: some View {
        if state.aiSession.canInsert || state.aiSession.canSelectReplyVariant {
            cancelTopBar(
                action: state.discardPendingAIAnswer,
                labelKey: "keyboard.assistant.discardPending",
                hintKey: "keyboard.assistant.discardPendingHint"
            )
        } else if state.canCancelAIInput {
            cancelTopBar(
                action: state.cancelAIInput,
                labelKey: "keyboard.ai.cancel",
                hintKey: "keyboard.ai.cancelHint"
            )
        } else if state.canCancelVoiceInput {
            cancelTopBar(
                action: state.cancelVoiceInput,
                labelKey: "keyboard.voice.cancel",
                hintKey: "keyboard.voice.cancelHint"
            )
        } else if showsClipboardSkillBar {
            // Fresh copy (or an OOBE lesson), no AI result yet: the top bar becomes
            // the only skill entry point (paste + every applicable skill + dismiss).
            clipboardSkillTopBar
        } else {
            ZStack {
                KeyboardTopControls(
                    state: state,
                    typing: typing,
                    palette: palette,
                    onInsert: onInsert
                )
                HStack {
                    leadingBrandOrPaste
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, KeyboardTopBarMetrics.nestedHorizontalInset)
        }
    }

    /// Fresh-copy top bar (no active result): paste + scrollable skills + dismiss.
    private var clipboardSkillTopBar: some View {
        HStack(spacing: 6) {
            leadingScrollRow(skills: restingBarSkills)
            // An OOBE lesson has no real copy to dismiss; its skill stays put.
            if !showsOOBEClipboardSkill {
                KeyboardCancelButton(
                    action: dismissClipboardPresentation,
                    accessibilityLabel: ExtL10n.text("keyboard.assistant.dismissClipboard"),
                    accessibilityHint: ExtL10n.text("keyboard.assistant.dismissClipboardHint"),
                    accessibilityIdentifier: "assistant.clipboard.dismiss"
                )
            }
        }
        .padding(.horizontal, KeyboardTopBarMetrics.nestedHorizontalInset)
    }

    /// Fresh copy with applicable skills and no active AI result to defer to.
    private var showsClipboardSkillBar: Bool {
        guard assistantIsResting, !restingBarSkills.isEmpty else { return false }
        #if DEBUG
        if Self.debugPreviewSkills?.isEmpty == false { return true }
        #endif
        if showsOOBEClipboardSkill { return true }
        guard state.oobePracticeSession == nil,
              state.clipboardHistoryEnabled,
              state.aiServiceAvailable,
              !state.aiSession.canInsert,
              !state.aiSession.canSelectReplyVariant,
              let newest = clipboardHistory.newestEntry,
              newest.id != state.dismissedClipboardSkillEntryID else {
            return false
        }
        return AIHintPool.isClipboardSkillWindowActive(
            clipboardHistoryEnabled: true,
            newestClipboard: newest
        )
    }

    /// The top-bar leading slot: a "Paste" glass capsule whenever a fresh copy is
    /// available (replacing the OSG logo), otherwise the logo itself. Copying is
    /// frequent, so this keeps a one-tap paste always in the same spot without a
    /// full-width suggestion strip.
    @ViewBuilder
    private var leadingBrandOrPaste: some View {
        if shouldShowClipboardSuggestion {
            pasteCapsule
        } else {
            KeyboardBrandLogo(action: state.openSettings)
        }
    }

    private var pasteCapsule: some View {
        Button(action: insertClipboardSuggestion) {
            Text(ExtL10n.string("keyboard.clipboard.paste"))
                .font(TypeStyle.footnote.weight(.semibold))
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .glassEffect(.regular.interactive(), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("assistant.clipboard.paste")
        .accessibilityLabel(ExtL10n.text("keyboard.clipboard.paste"))
    }

    private func cancelTopBar(
        action: @escaping () -> Void,
        labelKey: String,
        hintKey: String
    ) -> some View {
        HStack(spacing: 6) {
            // Paste + every applicable skill scroll together; the X stays put.
            leadingScrollRow(skills: topBarSkills)
            KeyboardCancelButton(
                action: action,
                accessibilityLabel: ExtL10n.text(labelKey),
                accessibilityHint: ExtL10n.text(hintKey),
                accessibilityIdentifier: cancelIdentifier(for: labelKey)
            )
        }
        .padding(.horizontal, KeyboardTopBarMetrics.nestedHorizontalInset)
    }

    /// Leading region of the clipboard top bars: the OSG logo when there's no
    /// fresh copy, otherwise a horizontally scrollable row whose first item is the
    /// Paste capsule followed by every applicable skill — so Paste scrolls along
    /// with the skills instead of staying pinned.
    @ViewBuilder
    private func leadingScrollRow(skills: [AIClipboardSkill]) -> some View {
        let paste = shouldShowClipboardSuggestion
        HStack(spacing: 6) {
            if !paste {
                KeyboardBrandLogo(action: state.openSettings)
            }
            if paste || !skills.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if paste {
                            pasteCapsule
                        }
                        ForEach(skills) { skill in
                            otherSkillCapsule(skill)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .scrollClipDisabled()
                // iOS 26+ 默认的 scroll edge effect（渐进模糊）会把顶栏的
                // 粘贴/技能胶囊糊掉——复制后这行一出现模糊就出现。
                .scrollEdgeEffectHidden()
            } else {
                Spacer(minLength: 0)
            }
        }
    }

    private func otherSkillCapsule(_ skill: AIClipboardSkill) -> some View {
        Button {
            state.submitAIClipboardSkill(skill, replyScene(for: skill))
        } label: {
            Text(clipboardSkillTitle(skill))
                .font(TypeStyle.footnote.weight(.semibold))
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .glassEffect(.regular.interactive(), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!state.aiServiceAvailable || state.aiSession.isBusy)
        .accessibilityIdentifier("assistant.otherSkill.\(skill.id)")
        .accessibilityLabel(Text(clipboardSkillTitle(skill)))
    }

    /// Capsules for the resting skill bar: the DEBUG preview, the one skill an
    /// OOBE lesson practises, or the ranked production list.
    private var restingBarSkills: [AIClipboardSkill] {
        #if DEBUG
        if let preview = Self.debugPreviewSkills, !preview.isEmpty {
            return debugSkillsDismissed ? [] : preview
        }
        #endif
        if let expectedSkillID = oobeExpectedSkillID {
            return AIClipboardSkillCatalog.catalog.filter { $0.id == expectedSkillID }
        }
        return topBarSkills
    }

    /// Skills that apply to the current copy, most-relevant first. This is the
    /// sole skill entry point now that the circular chips are gone; it shows with
    /// or without an active result (the invoked skill is excluded when active).
    ///
    /// Purely relevance-ranked: a skill appears only when its signal is present
    /// (a URL → Open / Summarize page; a phone → Call; a date/list → Events /
    /// Todos / Organize; long text → Summary; plus Reply as the message baseline).
    /// No blanket fallback, so Summary / Organize / Events / Notes do NOT show on
    /// an ordinary short message.
    private var topBarSkills: [AIClipboardSkill] {
        guard state.oobePracticeSession == nil,
              state.aiServiceAvailable,
              let newest = clipboardHistory.newestEntry else {
            return []
        }
        let activeID = state.activeClipboardSkillID
        // The ranker decides when Translate applies: foreign text, or
        // device-language text with a target language that differs from it.
        func present(_ list: [AIClipboardSkill]) -> [AIClipboardSkill] {
            list.filter { $0.id != activeID }
        }
        guard let snapshot = semanticRanking.snapshot,
              snapshot.entryID == newest.id else {
            // Analysis not ready yet — keep Reply reachable in the meantime.
            let reply = state.enabledClipboardSkills.first {
                $0.id == AIClipboardSkillCatalog.replyID
            }
            return present([reply].compactMap { $0 })
        }
        return present(
            ClipboardSkillSemanticRanker.recommended(
                skills: state.enabledClipboardSkills,
                sourceText: newest.text,
                analysis: snapshot.analysis,
                uiLanguage: state.uiLanguage,
                limit: 6,
                translationTargetLocaleId: state.clipboardTranslationTargetLocaleId
            )
        )
    }

    /// True when the current copy is in a language other than the user's, which
    /// decides the Translate chip's direction (and therefore its label).
    private var clipboardIsForeignLanguage: Bool {
        guard let newest = clipboardHistory.newestEntry,
              let snapshot = semanticRanking.snapshot,
              snapshot.entryID == newest.id else {
            return false
        }
        return ClipboardSkillSemanticRanker.isForeignLanguage(snapshot.analysis)
    }

    private func cancelIdentifier(for labelKey: String) -> String {
        switch labelKey {
        case "keyboard.assistant.dismissClipboard":
            return "assistant.clipboard.dismiss"
        case "keyboard.assistant.discardPending":
            return "assistant.pending.discard"
        default:
            return "assistant.cancel"
        }
    }

    // MARK: - Context

    @ViewBuilder
    private var contextArea: some View {
        ZStack {
            if let onboardingPracticeHint, !hasActiveStatus {
                Text(onboardingPracticeHint)
                    .font(TypeStyle.footnote.weight(.semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .frame(height: Layout.hotwordHeight)
                    .background(palette.accentMuted, in: Capsule())
            } else if let tip = state.skillTipText, !tip.isEmpty {
                IntrinsicWidthCap(maxWidth: Layout.skillTipMaxWidth) {
                    Text(tip)
                        .font(TypeStyle.body)
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .truncationMode(.tail)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .glassEffect(.regular, in: Capsule())
                }
                .accessibilityIdentifier("assistant.skillTip")
            } else if let content = semanticBadgeContent {
                semanticBadge(content)
            } else if hasActiveStatus {
                LiveTranscriptReader(state: state) { transcript in
                    if let status = activeStatus(lastTranscript: transcript) {
                        statusText(status.text, color: status.color)
                    }
                }
            } else if showsLongPressCoach {
                Text(ExtL10n.string("keyboard.assistant.longPressCoach"))
                    .font(TypeStyle.footnote.weight(.medium))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .frame(height: Layout.hotwordHeight)
                    .overlay(Capsule().stroke(palette.dividerStrong, lineWidth: 1))
            } else {
                hintCarousel
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Spacing.md)
    }

    private func semanticBadge(_ content: SemanticBadgeContent) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "tag.fill")
                .font(.system(size: 10, weight: .semibold))
                .accessibilityHidden(true)
            Text(content.text)
                .font(TypeStyle.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(palette.textSecondary)
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(palette.accentMuted, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("assistant.semantic.badge")
        .accessibilityLabel(Text(content.text))
    }

    private var semanticBadgeContent: SemanticBadgeContent? {
        #if DEBUG
        if let keys = Self.debugPreviewSemanticBadgeKeys {
            return SemanticBadgeContent(
                intentKey: keys.intent,
                domainKey: keys.domain
            )
        }
        #endif
        // Retired alongside the idle skill chips it accompanied: the copy flow now
        // goes straight to an auto result, so no standalone badge is shown.
        return nil
    }

    private func statusText(_ text: String, color: Color) -> some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    // Match the viewport height while short, then grow upward one
                    // complete line at a time as the live transcript wraps.
                    Text(text)
                        .font(TypeStyle.body)
                        .foregroundStyle(color)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(
                            maxWidth: .infinity,
                            minHeight: geometry.size.height,
                            alignment: .center
                        )
                        .id("assistant.status.text")
                }
                .scrollDisabled(true)
                .scrollEdgeEffectHidden()
                .onAppear {
                    proxy.scrollTo("assistant.status.text", anchor: .bottom)
                }
                .onChange(of: text) { _, _ in
                    // ASR partials update per word. Jump only by the resulting
                    // layout delta instead of animating every partial update.
                    proxy.scrollTo("assistant.status.text", anchor: .bottom)
                }
            }
        }
        .frame(height: Layout.statusViewportHeight)
        .frame(maxWidth: .infinity)
    }

    /// Whether a status line replaces the idle content. Never depends on the
    /// transcript text, so this surface does not re-render per ASR partial.
    private var hasActiveStatus: Bool {
        activeStatus(lastTranscript: "") != nil
    }

    /// `lastTranscript` is passed in so only `LiveTranscriptReader` tracks it.
    private func activeStatus(lastTranscript: String) -> (text: String, color: Color)? {
        if let error = state.aiSession.errorMessage,
           !error.isEmpty,
           !ordinaryPipelineIsActive {
            return (error, palette.warning)
        }
        switch state.aiSession.phase {
        case .preparing:
            return (ExtL10n.string("keyboard.placeholder.preparing"), palette.textSecondary)
        case .listening:
            return (
                state.aiSession.transcript.isEmpty
                    ? ExtL10n.string("keyboard.ai.listening")
                    : state.aiSession.transcript,
                palette.textPrimary
            )
        case .recognizing:
            return (
                state.aiSession.transcript.isEmpty
                    ? ExtL10n.string("keyboard.ai.recognizing")
                    : state.aiSession.transcript,
                palette.textSecondary
            )
        case .generating:
            return (aiGeneratingStatus, palette.textSecondary)
        case .inactive, .idle, .ready, .awaitingSend, .inserted, .sent, .failed:
            break
        }

        switch state.phase {
        case .idle:
            if !state.micDisabledHint.isEmpty {
                return (state.micDisabledHint, palette.warning)
            }
            return nil
        case .requestingPermissions:
            return (
                lastTranscript.isEmpty
                    ? ExtL10n.string("keyboard.placeholder.preparing")
                    : lastTranscript,
                palette.textSecondary
            )
        case .recording:
            return (lastTranscript.isEmpty ? " " : lastTranscript, palette.textPrimary)
        case .processing:
            return (
                lastTranscript.isEmpty
                    ? ExtL10n.string("keyboard.placeholder.processing")
                    : lastTranscript,
                palette.textSecondary
            )
        case .error(_, let message):
            return (message ?? ExtL10n.string("keyboard.placeholder.error"), palette.warning)
        case .denied(let reason):
            let key = reason == .mic ? "keyboard.denied.mic" : "keyboard.denied.speech"
            return (ExtL10n.string(key), palette.warning)
        }
    }

    private var aiGeneratingStatus: String {
        switch state.pendingClipboardSkillID {
        case AIClipboardSkillCatalog.extractTodosID:
            return ExtL10n.string("keyboard.ai.skill.extracting")
        case AIClipboardSkillCatalog.extractEventsID:
            return ExtL10n.string("keyboard.ai.skill.extractingEvents")
        case AIClipboardSkillCatalog.navigateID:
            return ExtL10n.string("keyboard.ai.skill.extractingAddress")
        case AIClipboardSkillCatalog.saveToNotesID:
            return ExtL10n.string("keyboard.ai.skill.namingNote")
        default:
            if !state.aiSession.transcript.isEmpty,
               !AIClipboardPrompt.isInternalPrompt(state.aiSession.transcript) {
                return state.aiSession.transcript
            }
            return ExtL10n.string("keyboard.ai.thinking")
        }
    }

    private var hintCarousel: some View {
        IntrinsicWidthCap(maxWidth: Layout.hotwordMaxWidth) {
            Button {
                guard let hint = currentHint else { return }
                state.submitAIHint(hint)
            } label: {
                HStack(spacing: 6) {
                    if let hint = currentHint {
                        Image(systemName: hint.visualKind.systemImage)
                            .font(TypeStyle.footnote.weight(.semibold))
                    }
                    Text(currentHint.map(\.resolvedDisplayText)
                        ?? ExtL10n.string("keyboard.ai.placeholder"))
                        .font(TypeStyle.footnote.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .foregroundStyle(palette.textSecondary)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .frame(height: Layout.hotwordHeight)
                .contentShape(Capsule())
                .overlay(Capsule().stroke(palette.dividerStrong, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .contentShape(Capsule())
            .disabled(currentHint == nil || !state.aiServiceAvailable || !assistantIsResting)
            .accessibilityIdentifier("assistant.hint")
            .accessibilityLabel(
                Text(currentHint.map(\.resolvedDisplayText)
                    ?? ExtL10n.string("keyboard.ai.placeholder"))
            )
        }
        .opacity(hintOpacity)
        .contentShape(Capsule())
    }

    // MARK: - Clipboard skills

    private func replyScene(for skill: AIClipboardSkill) -> AIClipboardReplyScene? {
        guard skill.id == AIClipboardSkillCatalog.replyID,
              state.oobePracticeSession == nil,
              let newest = clipboardHistory.newestEntry,
              let snapshot = semanticRanking.snapshot,
              snapshot.entryID == newest.id else {
            return nil
        }
        return AIClipboardReplyScene.resolve(
            from: snapshot.analysis,
            sourceText: newest.text
        )
    }

    private func clipboardSkillTitle(_ skill: AIClipboardSkill) -> String {
        // Capsules stay short: use the plain skill title, not the verbose
        // "Translate to <language>" form.
        if let custom = skill.customName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return custom
        }
        // Device-language text translates into the configured target, so the
        // chip names it ("翻译英语"). Foreign text keeps the plain title. The
        // OOBE practice chip always keeps the plain title its hint refers to.
        if skill.id == AIClipboardSkillCatalog.translateID,
           state.oobePracticeSession == nil,
           !clipboardIsForeignLanguage {
            return AIClipboardSkillCatalog.translateToTargetButtonTitle(
                translationTargetLocaleId: state.clipboardTranslationTargetLocaleId,
                uiLanguage: state.uiLanguage
            )
        }
        return ExtL10n.string(skill.titleKey)
    }

    private var showsOOBEClipboardSkill: Bool {
        oobeExpectedSkillID != nil
    }

    private var oobeExpectedSkillID: String? {
        switch state.oobePracticeSession?.expectedFeature {
        case .clipboardTranslate:
            return AIClipboardSkillCatalog.translateID
        case .clipboardReply:
            return AIClipboardSkillCatalog.replyID
        case .voiceInput, .askAI, nil:
            return nil
        }
    }

    private var onboardingPracticeHint: String? {
        switch state.oobePracticeSession?.expectedFeature {
        case .voiceInput:
            return ExtL10n.string("keyboard.onboarding.practice.mic")
        case .clipboardTranslate:
            return ExtL10n.string("keyboard.onboarding.practice.translate")
        case .clipboardReply:
            return ExtL10n.string("keyboard.onboarding.practice.reply")
        case .askAI:
            return ExtL10n.string("keyboard.onboarding.practice.askAI")
        case nil:
            return state.isOnboardingPracticeActive
                ? ExtL10n.string("keyboard.onboarding.practice.mic")
                : nil
        }
    }

    // MARK: - Primary actions

    private var primaryActionRow: some View {
        ZStack {
            // The key row already carries space / delete, so the mic stands alone.
            if !state.usesVoiceKeyRow {
                HStack {
                    primarySideButton(leading: true)
                        .offset(x: Layout.sideButtonEdgeInset)
                    Spacer(minLength: 0)
                    primarySideButton(leading: false)
                        .offset(x: -Layout.sideButtonEdgeInset)
                }
                .opacity(sideButtonsVisible ? 1 : 0)
                .allowsHitTesting(sideButtonsVisible)
                .accessibilityHidden(!sideButtonsVisible)
            }

            microphoneButton
        }
        .frame(maxWidth: Layout.actionClusterMaxWidth)
        .frame(maxWidth: .infinity)
    }

    /// Handedness rule shared by the circle cluster and the key row: space and
    /// edit share one side, delete and undo the other.
    private func placesSpaceAndEdit(leading: Bool) -> Bool {
        let swapped = state.handednessPreference.swapsActionKeys
        return leading ? swapped : !swapped
    }

    @ViewBuilder
    private func primarySideButton(leading: Bool) -> some View {
        if placesSpaceAndEdit(leading: leading) {
            circleActionButton(
                systemName: "space",
                label: ExtL10n.string("keyboard.assistant.space"),
                action: state.insertSpace
            )
            .accessibilityIdentifier("assistant.space")
        } else {
            repeatingDeleteButton
        }
    }

    private var microphoneButton: some View {
        ZStack {
            Capsule()
                .fill(.clear)
                .glassEffect(
                    .regular.tint(microphoneTint).interactive(),
                    in: Capsule()
                )
            if let timeline = activeDictationProgress {
                dictationProgressFill(timeline)
            }
            microphoneContent
        }
        .frame(width: primaryButtonWidth, height: primaryButtonHeight)
        .contentShape(Capsule())
        .scaleEffect(microphoneIsPressable ? 1 : 0.99)
        .onLongPressGesture(
            minimumDuration: 0.45,
            maximumDistance: 120,
            pressing: handleMicrophonePressing,
            perform: beginAIMicrophone
        )
        // Processing is an explicit waiting state: the capsule stays visible
        // for feedback but must not react to taps or Liquid Glass presses.
        .allowsHitTesting(microphoneIsPressable)
        .accessibilityElement()
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("assistant.mic.\(microphoneStateIdentifier)")
        .accessibilityLabel(ExtL10n.text("keyboard.assistant.micA11y"))
        .accessibilityHint(ExtL10n.text("keyboard.assistant.micHint"))
        .accessibilityAction(named: ExtL10n.text("keyboard.assistant.dictationAction")) {
            guard microphoneIsPressable else { return }
            state.tapMic()
        }
        .accessibilityAction(named: ExtL10n.text("keyboard.assistant.aiAction")) {
            guard assistantIsResting else { return }
            state.tapAIMic()
        }
        .disabled(!microphoneIsPressable)
    }

    @ViewBuilder
    private var microphoneContent: some View {
        if state.assistantInsertionSucceeded {
            Image(systemName: "checkmark")
                .font(.system(size: 27, weight: .bold))
                .foregroundStyle(OSGColor.fixedLightContent)
        } else {
            switch state.aiSession.phase {
            case .listening:
                waveform(color: OSGColor.fixedLightContent)
            case .preparing, .recognizing, .generating:
                ProgressView().tint(OSGColor.fixedLightContent)
            case .inactive, .idle, .ready, .awaitingSend, .inserted, .sent, .failed:
                ordinaryMicrophoneContent
            }
        }
    }

    /// Dictation wait rendered as a fill; AI phases keep their own spinner.
    private var activeDictationProgress: DictationProgressTimeline? {
        guard state.phase == .processing, !state.aiSession.isBusy else { return nil }
        return state.dictationProgress
    }

    /// Leading-edge fill in the brand colour. The real result swaps the
    /// capsule to the solid accent success state, which reads as reaching 100 %.
    private func dictationProgressFill(_ timeline: DictationProgressTimeline) -> some View {
        TimelineView(.animation) { context in
            let fraction = DictationProgressEstimator.fraction(
                for: timeline,
                at: context.date.timeIntervalSince1970
            )
            GeometryReader { proxy in
                Rectangle()
                    .fill(palette.accent)
                    .frame(width: proxy.size.width * fraction)
            }
        }
        .clipShape(Capsule())
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var ordinaryMicrophoneContent: some View {
        switch state.phase {
        case .recording:
            waveform(color: OSGColor.recordingWaveform)
        case .processing where activeDictationProgress != nil:
            Image(systemName: "ellipsis")
                .font(.system(size: 25, weight: .bold))
                .foregroundStyle(OSGColor.fixedLightContent)
                .symbolEffect(.variableColor.iterative, options: .repeating)
        case .requestingPermissions, .processing:
            ProgressView().tint(OSGColor.fixedLightContent)
        case .error:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 25, weight: .semibold))
                .foregroundStyle(OSGColor.fixedLightContent)
        case .idle, .denied:
            Image(systemName: "mic.fill")
                .font(TypeStyle.title.weight(.semibold))
                .foregroundStyle(OSGColor.fixedLightContent)
                .symbolEffect(.breathe, isActive: micIsHoldingForAI)
        }
    }

    private func waveform(color: Color) -> some View {
        AssistantWaveform(state: state, color: color)
    }

    private var microphoneTint: Color {
        if state.assistantInsertionSucceeded {
            return palette.accent
        }
        if micIsHoldingForAI {
            return palette.aiTeal
        }
        switch state.aiSession.phase {
        case .listening:
            return palette.aiTeal
        case .preparing, .recognizing, .generating:
            // Match ordinary dictation's non-interactive waiting appearance,
            // including hint-card requests that start directly in generation.
            return palette.recordRed.opacity(0.72)
        case .inactive, .idle, .ready, .awaitingSend, .inserted, .sent, .failed:
            break
        }
        switch state.phase {
        case .recording:
            return palette.recordRed
        case .processing where activeDictationProgress != nil:
            // Unfilled track of the progress fill.
            return palette.accent.opacity(0.35)
        case .requestingPermissions, .processing:
            return palette.recordRed.opacity(0.72)
        case .error, .denied:
            return palette.warning
        case .idle:
            return palette.accent
        }
    }

    private var microphoneStateIdentifier: String {
        switch state.aiSession.phase {
        case .preparing:
            return "aiPreparing"
        case .listening:
            return "aiListening"
        case .recognizing:
            return "aiRecognizing"
        case .generating:
            return "aiGenerating"
        case .inactive, .idle, .ready, .awaitingSend, .inserted, .sent, .failed:
            break
        }
        switch state.phase {
        case .requestingPermissions:
            return "dictationPreparing"
        case .recording:
            return "dictationRecording"
        case .processing:
            return "dictationProcessing"
        case .error:
            return "error"
        case .denied:
            return "denied"
        case .idle:
            return state.assistantInsertionSucceeded ? "success" : "idle"
        }
    }

    private var primaryButtonWidth: CGFloat {
        KeyboardChromeLayout.usesCompactVoiceMetrics(width: state.layoutWidth)
            ? Layout.compactPrimaryWidth
            : Layout.primaryWidth
    }

    private var primaryButtonHeight: CGFloat {
        KeyboardChromeLayout.usesCompactVoiceMetrics(width: state.layoutWidth)
            || state.usesCompactHeightPhoneLayoutMetrics
            ? Layout.compactPrimaryHeight
            : Layout.primaryHeight
    }

    private func handleMicrophonePressing(_ pressing: Bool) {
        if pressing {
            micLongPressConsumed = false
            guard microphoneIsPressable else { return }
            state.setMicTouchActive(true)
            if assistantIsResting {
                withAnimation(.easeOut(duration: 0.12)) {
                    micIsHoldingForAI = true
                }
            }
            return
        }
        state.setMicTouchActive(false)
        withAnimation(.easeOut(duration: 0.12)) {
            micIsHoldingForAI = false
        }
        if micLongPressConsumed {
            micLongPressConsumed = false
            return
        }
        handleMicrophoneTap()
    }

    private func beginAIMicrophone() {
        guard assistantIsResting else { return }
        micLongPressConsumed = true
        showsLongPressCoach = false
        KeyboardHapticFeedback.play(
            role: .action,
            intensity: state.keyboardHapticIntensity
        )
        state.tapAIMic()
    }

    private func handleMicrophoneTap() {
        guard microphoneIsPressable else { return }
        if state.aiSession.phase == .listening {
            state.tapAIMic()
        } else {
            state.tapMic()
        }
    }

    private var microphoneIsPressable: Bool {
        if state.aiSession.isBusy {
            return state.aiSession.phase == .listening
        }
        switch state.phase {
        case .processing, .requestingPermissions:
            return false
        case .idle, .recording, .error, .denied:
            return !state.micDisabled
        }
    }

    // MARK: - Secondary actions

    private var secondaryActionRow: some View {
        ZStack {
            HStack(spacing: 0) {
                lowerActionCluster(leading: true)
                Spacer(minLength: 0)
                lowerActionCluster(leading: false)
            }
            .opacity(sideButtonsVisible ? 1 : 0)
            .allowsHitTesting(sideButtonsVisible)
            .accessibilityHidden(!sideButtonsVisible)

            fieldActionButton
        }
        .frame(maxWidth: Layout.actionClusterMaxWidth)
        .frame(maxWidth: .infinity)
        .opacity(activePipeline ? 0 : 1)
        .allowsHitTesting(!activePipeline)
        .accessibilityHidden(activePipeline)
    }

    /// No globe here: switching input modes stays on the typing tab.
    private func lowerActionCluster(leading: Bool) -> some View {
        lowerSideButton(leading: leading)
            .offset(x: leading
                ? Layout.sideButtonEdgeInset
                : -Layout.sideButtonEdgeInset)
    }

    @ViewBuilder
    private func lowerSideButton(leading: Bool) -> some View {
        if placesSpaceAndEdit(leading: leading) {
            circleActionButton(
                systemName: "pencil.line",
                label: ExtL10n.string("keyboard.edit.apply"),
                disabled: !state.editAvailable,
                onPressingChanged: state.setMicTouchActive,
                action: state.beginEditLastInput
            )
            .accessibilityIdentifier("assistant.edit")
            .opacity(state.editAvailable ? 1 : 0)
            .accessibilityHidden(!state.editAvailable)
        } else {
            circleActionButton(
                systemName: "arrow.uturn.backward",
                label: ExtL10n.string("keyboard.undoA11y"),
                disabled: !state.undoAvailable,
                action: state.undoLastInsertion
            )
            .accessibilityIdentifier("assistant.undo")
            .opacity(state.undoAvailable ? 1 : 0)
            .accessibilityHidden(!state.undoAvailable)
        }
    }

    private var fieldActionButton: some View {
        Button(action: performFieldAction) {
            Image(systemName: fieldActionSystemImage)
                .font(TypeStyle.title3)
                .foregroundStyle(fieldActionButtonForeground)
                .frame(
                    width: fieldActionButtonWidth,
                    height: KeyboardChromeLayout.assistantActionCapsuleHeight
                )
                .background(fieldActionButtonFill, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!state.assistantActionAvailable)
        .accessibilityIdentifier(
            "assistant.action.\(state.returnKeyRole.assistantActionIdentifier)"
        )
        .accessibilityLabel(ExtL10n.text(state.returnKeyRole.titleKey))
    }

    private var fieldActionSystemImage: String {
        fieldActionConfirmationVisible
            ? "checkmark"
            : state.returnKeyRole.assistantActionSystemImage
    }

    private var fieldActionButtonFill: Color {
        state.assistantActionAvailable
            ? NativeKeyboardKeyColors.fill(for: colorScheme)
            : NativeKeyboardKeyColors.pressedFill(for: colorScheme)
    }

    private var fieldActionButtonForeground: Color {
        state.assistantActionAvailable
            ? NativeKeyboardKeyColors.text(for: colorScheme)
            : NativeKeyboardKeyColors.text(for: colorScheme).opacity(0.58)
    }

    private func performFieldAction() {
        guard state.assistantActionAvailable else { return }
        state.performAssistantFieldAction()
        fieldActionConfirmationVisible = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(550))
            fieldActionConfirmationVisible = false
        }
    }

    private var fieldActionButtonWidth: CGFloat {
        compactIPadLayout
            ? Layout.compactIPadFieldActionWidth
            : Layout.fieldActionWidth
    }

    // MARK: - Key row (iPad, unfolded iPhone Duo)

    /// `[space][edit][ send ][undo][delete]` for a right-handed setting;
    /// handedness mirrors the row. Every key calls the same action as its phone
    /// circle — only placement and key face differ. No globe here: switching
    /// input modes stays on the typing tab.
    private var voiceKeyRow: some View {
        GeometryReader { proxy in
            let row = VoiceKeyRowLayout.make(rowWidth: proxy.size.width)
            let height = proxy.size.height
            ZStack(alignment: .topLeading) {
                keyRowSlot(row.leadingSide, height: height) { keyRowSideKey(leading: true) }
                keyRowSlot(row.leadingContext, height: height) { keyRowContextKey(leading: true) }
                keyRowSlot(row.send, height: height) { keyRowSendKey }
                keyRowSlot(row.trailingContext, height: height) { keyRowContextKey(leading: false) }
                keyRowSlot(row.trailingSide, height: height) { keyRowSideKey(leading: false) }
            }
        }
    }

    private func keyRowSlot<Content: View>(
        _ slot: VoiceKeyRowLayout.Slot,
        height: CGFloat,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .frame(width: slot.width, height: height)
            .position(x: slot.midX, y: height / 2)
    }

    /// Keys stay in place while dictation / AI runs; they grey out instead of
    /// hiding so the row never jumps and a held mic cannot hit them.
    private var keyRowKeysEnabled: Bool {
        assistantIsResting
    }

    @ViewBuilder
    private func keyRowSideKey(leading: Bool) -> some View {
        if placesSpaceAndEdit(leading: leading) {
            RectangularToolbarButton(
                systemName: "space",
                label: ExtL10n.string("keyboard.assistant.space"),
                disabled: !keyRowKeysEnabled,
                hapticIntensity: state.keyboardHapticIntensity,
                action: state.insertSpace
            )
            .accessibilityIdentifier("assistant.space")
        } else {
            RepeatingDeleteButton(
                disabled: !keyRowKeysEnabled,
                hapticIntensity: state.keyboardHapticIntensity,
                action: state.deleteBackward
            )
            .accessibilityIdentifier("assistant.delete")
            .accessibilityLabel(Text(ExtL10n.string("keyboard.assistant.delete")))
        }
    }

    /// Undo / edit are always shown here and grey out while unavailable.
    @ViewBuilder
    private func keyRowContextKey(leading: Bool) -> some View {
        if placesSpaceAndEdit(leading: leading) {
            RectangularToolbarButton(
                systemName: "pencil.line",
                label: ExtL10n.string("keyboard.edit.apply"),
                disabled: !state.editAvailable || !keyRowKeysEnabled,
                hapticIntensity: state.keyboardHapticIntensity,
                onPressingChanged: state.setMicTouchActive,
                action: state.beginEditLastInput
            )
            .accessibilityIdentifier("assistant.edit")
            .accessibilityHidden(!state.editAvailable)
        } else {
            RectangularToolbarButton(
                systemName: "arrow.uturn.backward",
                label: ExtL10n.string("keyboard.undoA11y"),
                disabled: !state.undoAvailable || !keyRowKeysEnabled,
                hapticIntensity: state.keyboardHapticIntensity,
                action: state.undoLastInsertion
            )
            .accessibilityIdentifier("assistant.undo")
            .accessibilityHidden(!state.undoAvailable)
        }
    }

    /// Same icon, enablement and check-mark confirmation as `fieldActionButton`.
    private var keyRowSendKey: some View {
        Button(action: performFieldAction) {
            Image(systemName: fieldActionSystemImage)
                .font(TypeStyle.title3)
                .foregroundStyle(fieldActionButtonForeground)
        }
        .buttonStyle(
            NativeKeyboardKeyStyle(
                fill: fieldActionButtonFill,
                pressedFill: NativeKeyboardKeyColors.pressedFill(for: colorScheme),
                border: palette.divider,
                cornerRadius: KeyboardChromeLayout.actionKeyCornerRadius
            )
        )
        .disabled(!state.assistantActionAvailable || activePipeline)
        .opacity(activePipeline ? 0.38 : 1)
        .accessibilityIdentifier(
            "assistant.action.\(state.returnKeyRole.assistantActionIdentifier)"
        )
        .accessibilityLabel(ExtL10n.text(state.returnKeyRole.titleKey))
    }

    private var lowerCircleSize: CGFloat {
        compactIPadLayout ? Layout.compactIPadCircleSize : Layout.circleSize
    }

    private var compactIPadLayout: Bool {
        KeyboardChromeLayout.usesCompactIPadVoiceMetrics(
            isIPad: state.usesIPadLayoutMetrics,
            width: state.layoutWidth
        )
    }

    private func circleActionButton(
        systemName: String,
        label: String,
        disabled: Bool = false,
        onPressingChanged: @escaping (Bool) -> Void = { _ in },
        action: @escaping () -> Void
    ) -> some View {
        RectangularToolbarButton(
            systemName: systemName,
            label: label,
            disabled: disabled,
            usesLiquidGlass: true,
            usesCircleGlass: true,
            hapticIntensity: state.keyboardHapticIntensity,
            onPressingChanged: onPressingChanged,
            action: action
        )
        .frame(width: lowerCircleSize, height: lowerCircleSize)
    }

    private var repeatingDeleteButton: some View {
        RepeatingPressButton(
            disabled: false,
            hapticIntensity: state.keyboardHapticIntensity,
            action: state.deleteBackward
        ) { isPressed in
            ZStack {
                Color.clear
                Image(systemName: "delete.left")
                    .font(TypeStyle.headline)
                    .foregroundStyle(NativeKeyboardKeyColors.text(for: colorScheme))
            }
            .frame(width: lowerCircleSize, height: lowerCircleSize)
            .glassEffect(.regular.interactive(), in: Circle())
            .scaleEffect(isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.08), value: isPressed)
        }
        .accessibilityIdentifier("assistant.delete")
        .accessibilityLabel(Text(ExtL10n.string("keyboard.assistant.delete")))
    }

    // MARK: - Visibility and clipboard

    private var assistantIsResting: Bool {
        guard !state.aiSession.isBusy,
              !state.aiSession.canInsert,
              !state.aiSession.canSelectReplyVariant else {
            return false
        }
        switch state.phase {
        case .idle, .error, .denied:
            return true
        case .requestingPermissions, .recording, .processing:
            return false
        }
    }

    private var activePipeline: Bool {
        if state.aiSession.isBusy { return true }
        return ordinaryPipelineIsActive
    }

    private var ordinaryPipelineIsActive: Bool {
        switch state.phase {
        case .requestingPermissions, .recording, .processing:
            return true
        case .idle, .error, .denied:
            return false
        }
    }

    private var sideButtonsVisible: Bool {
        assistantIsResting
    }

    private var shouldShowClipboardSuggestion: Bool {
        guard state.canShowClipboardEntry else { return false }
        guard let text = state.clipboardSuggestionText, !text.isEmpty else { return false }
        return true
    }

    private func insertClipboardSuggestion() {
        state.dismissedClipboardSkillEntryID = clipboardHistory.newestEntry?.id
        if let text = state.clipboardSuggestionText {
            state.insertClipboardText(text)
        }
    }

    private func dismissClipboardPresentation() {
        #if DEBUG
        if Self.debugPreviewSkills != nil {
            debugSkillsDismissed = true
        }
        #endif
        state.dismissedClipboardSkillEntryID = clipboardHistory.newestEntry?.id
        state.dismissClipboardSuggestion()
    }

    // MARK: - Carousel

    private func resetCarousel() {
        reloadHintPool(resetBag: true)
        guard semanticBadgeContent == nil else { return }
        showNextHint(animated: false)
    }

    private func reloadHintPool(resetBag: Bool) {
        let locale = AIHintLocaleResolver.packLocale()
        let pack = AIHintStore.resolvedPack(locale: locale)
        poolCards = AIHintPool.activeCards(pack: pack)
        if resetBag {
            carouselBag.reset()
        }
    }

    private func showNextHint(animated: Bool) {
        guard let next = carouselBag.next(from: poolCards) else {
            currentHint = nil
            return
        }
        if animated, !reduceMotion {
            withAnimation(.easeOut(duration: 0.18)) { hintOpacity = 0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                currentHint = next
                withAnimation(.easeIn(duration: 0.18)) { hintOpacity = 1 }
            }
        } else {
            currentHint = next
            hintOpacity = 1
        }
    }
}

/// Uses a subview's intrinsic width until it reaches a visual cap. Unlike
/// `frame(maxWidth:)`, this layout does not expand short labels to the cap,
/// so each capsule and its complete hit target follow the actual content.
/// Reads `state.level` in its own body so the 200 ms mic level tick re-renders
/// only these bars instead of the whole assistant surface.
private struct AssistantWaveform: View {
    let state: KeyboardState
    let color: Color

    var body: some View {
        WaveformView(
            level: state.level,
            barCount: 7,
            color: color,
            active: true
        )
        .frame(width: 38, height: 26)
        .clipped()
    }
}

/// Reads `state.lastTranscript` in its own body so per-word ASR partials
/// re-render only the status line.
private struct LiveTranscriptReader<Content: View>: View {
    let state: KeyboardState
    @ViewBuilder let content: (String) -> Content

    var body: some View {
        content(state.lastTranscript)
    }
}

private struct IntrinsicWidthCap: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let ideal = subview.sizeThatFits(.unspecified)
        let availableWidth = min(proposal.width ?? maxWidth, maxWidth)
        let width = min(ideal.width, availableWidth)
        let fitted = subview.sizeThatFits(
            ProposedViewSize(width: width, height: proposal.height)
        )
        return CGSize(width: width, height: fitted.height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard let subview = subviews.first else { return }
        subview.place(
            at: CGPoint(x: bounds.midX, y: bounds.midY),
            anchor: .center,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
        )
    }
}

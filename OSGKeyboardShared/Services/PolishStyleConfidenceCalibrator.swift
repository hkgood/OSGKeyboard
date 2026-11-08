// PolishStyleConfidenceCalibrator.swift
// OSGKeyboard · Shared
//
// Code-owned accumulation of personal-style confidence across relearns.
//
// The evidence extractor reports a confidence for the slice it was shown. On
// an incremental relearn that slice is only the newest examples plus a
// compact prior, so the model's number is a *quality* judgment with no sense
// of how much was already learned. Left alone it stays flat (or erodes) no
// matter how much the user dictates. The calibrator turns "more consistent
// evidence" into "higher confidence" deterministically:
//
//   merged = max(model, anchor + (1 - anchor) * saturatingGain(new evidence))
//
// where `anchor` is the previous generation's confidence. The floor is
// withheld whenever the model reports a real contradiction or a large
// unexplained drop, so genuine preference change can still lower it.

import Foundation

enum PolishStyleConfidenceCalibrator {
    /// Evidence examined in this round only (never cumulative totals).
    struct NewEvidence: Equatable {
        let asrEffectiveCharacterCount: Int
        let asrUserEditedExampleCount: Int
        let replyExampleCount: Int
        let replyFinalEditCount: Int

        /// A user's own revision teaches far more than a raw character.
        /// Weights are expressed in "effective characters".
        var weightedAmount: Double {
            Double(asrEffectiveCharacterCount)
                + Double(asrUserEditedExampleCount) * PolishStyleConfidenceCalibrator.userEditWeight
                + Double(replyFinalEditCount) * PolishStyleConfidenceCalibrator.replyFinalEditWeight
                + Double(replyExampleCount) * PolishStyleConfidenceCalibrator.replyExampleWeight
        }
    }

    /// Weighted amount at which ~63% of the remaining headroom is closed.
    /// With the 500-character incremental gate one round adds roughly a tenth
    /// of the headroom; a full 2,500-character round adds about 40%.
    static let gainScale = 5_000.0
    static let userEditWeight = 300.0
    static let replyFinalEditWeight = 400.0
    static let replyExampleWeight = 100.0
    /// Ceiling for confidence that was *accumulated* rather than reported:
    /// a personal style is never certain.
    static let accumulatedConfidenceCeiling = 0.95
    /// A model drop larger than this without a recorded contradiction is read
    /// as the model having seen something real, so no floor is applied.
    static let maximumUnexplainedDrop = 0.2
    /// Mirrors the extractor's contract: `sufficient` needs this much.
    static let sufficientConfidence = 0.5

    /// Returns `evidence` with its overall confidence (and, when the floor
    /// crosses the sufficiency line, its status) raised to the accumulated
    /// floor. A full run, or a prior without a recorded confidence, is
    /// returned unchanged.
    static func calibrate(
        _ evidence: PolishStyleLearningEvidence,
        prior: PolishStyleLearningPriorEvidence?,
        newEvidence: NewEvidence
    ) -> PolishStyleLearningEvidence {
        guard let prior, let anchor = prior.confidence,
              anchor.isFinite, (0...1).contains(anchor) else {
            return evidence
        }

        let priorContradictions = prior.asr.contradictions.count
            + prior.reply.contradictions.count
        let currentContradictions = evidence.asr.contradictions.count
            + evidence.reply.contradictions.count
        // New contradictions or a sharp unexplained drop mean the user's
        // behaviour moved; honour the model and let confidence fall.
        guard currentContradictions <= priorContradictions,
              evidence.confidence >= anchor - maximumUnexplainedDrop else {
            return evidence
        }

        let progress = 1 - exp(-max(0, newEvidence.weightedAmount) / gainScale)
        let ceiling = max(anchor, accumulatedConfidenceCeiling)
        let accumulated = min(anchor + (1 - anchor) * progress, ceiling)
        guard accumulated > evidence.confidence else { return evidence }

        let hasTraits = !evidence.asr.traits.isEmpty || !evidence.reply.traits.isEmpty
        let status: PolishStyleLearningEvidence.Status =
            accumulated >= sufficientConfidence && hasTraits ? .sufficient : evidence.status
        return PolishStyleLearningEvidence(
            status: status,
            confidence: accumulated,
            asr: evidence.asr,
            reply: evidence.reply
        )
    }
}

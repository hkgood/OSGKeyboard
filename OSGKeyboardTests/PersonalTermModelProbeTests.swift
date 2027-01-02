import FoundationModels
import OSGKeyboardShared
import UIKit
import XCTest

final class PersonalTermModelProbeTests: XCTestCase {
    private struct Input: Decodable {
        struct Row: Decodable {
            let raw: String
            let final: String
        }
        let rows: [Row]
    }

    @MainActor
    func testOnDeviceExtraction() async throws {
        let path = URL.documentsDirectory.appending(path: "PersonalTermProbe.json")
        guard FileManager.default.fileExists(atPath: path.path) else {
            throw XCTSkip("Requires a local cloud replay report in Documents/PersonalTermProbe.json")
        }
        let input = try JSONDecoder().decode(Input.self, from: Data(contentsOf: path))
        let row = try XCTUnwrap(input.rows.first)
        let model = SystemLanguageModel.default
        let chinese = model.supportsLocale(Locale(identifier: "zh-Hans-CN"))
        print("TERM_PROBE iOS=\(UIDevice.current.systemVersion) availability=\(model.availability) zhHansCN=\(chinese)")
        guard model.isAvailable, chinese else { return }
        for (label, text) in [("raw", row.raw), ("final", row.final), ("finalRepeat", row.final), ("rawRepeat", row.raw)] {
            let start = OSGDiag.physFootprintMB()
            var peak = start
            let sampler = Task { @MainActor in
                while !Task.isCancelled {
                    peak = max(peak, OSGDiag.physFootprintMB())
                    try await Task.sleep(for: .milliseconds(20))
                }
            }
            let clock = ContinuousClock.now
            let session = LanguageModelSession(model: model, instructions: """
            从听写文本中提取明确出现的产品、品牌、公司和软件专名。逐字保留原文拼写和空格。
            不要猜测、纠错或补充。忽略普通词和泛称。去重，按出现顺序每行输出一个名字，不加解释。
            """)
            do {
                let response = try await session.respond(to: text, options: GenerationOptions(sampling: .greedy))
                print("TERM_PROBE \(label) terms=\(response.content.components(separatedBy: .newlines).joined(separator: "|"))")
            } catch {
                print("TERM_PROBE \(label) error=\(error)")
                XCTFail("On-device generation failed")
            }
            sampler.cancel()
            let end = OSGDiag.physFootprintMB()
            print("TERM_PROBE \(label) elapsed=\(clock.duration(to: .now)) start=\(start) peak=\(max(peak, end)) end=\(end)")
        }
    }
}

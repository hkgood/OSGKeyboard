import Foundation
import OSGKeyboardShared
import XCTest

final class PersonalTermCloudProbeTests: XCTestCase {
    private struct Input: Decodable {
        struct Row: Decodable { let polishInput: String }
        let rows: [Row]
    }

    private actor ExtractingClient: LLMClient {
        struct Reply: Decodable {
            let text: String
            let terms: [String]
        }
        let upstream: any LLMClient
        nonisolated let requestTimeout: TimeInterval
        private(set) var terms: [String]?

        init(_ client: any LLMClient) {
            upstream = client
            requestTimeout = client.requestTimeout
        }

        func polish(_ text: String, systemPrompt: String, timeout: TimeInterval?) async throws -> String {
            try await polish(text, systemPrompt: systemPrompt, timeout: timeout, options: .polishDefault)
        }

        func polish(_ text: String, systemPrompt: String, timeout: TimeInterval?,
                    options: LLMGenerationOptions) async throws -> String {
            let format = """

            本次测试仅覆盖上述输出格式要求。仍按原规则润色，完整成稿放在 text 字段。
            从成稿中提取明确出现的产品、品牌、公司和软件专名，按首次出现顺序去重，保留成稿拼写。
            忽略泛称、普通技术用语及未出现在正文的词。仅输出合法 JSON，禁止 Markdown。
            格式 {"text":"完整成稿","terms":["专名"]}，无专名时 terms 为 []。
            """
            let value = try await upstream.polish(text, systemPrompt: systemPrompt + format, timeout: timeout, options: options)
            let reply = try JSONDecoder().decode(Reply.self, from: Data(value.utf8))
            terms = reply.terms
            return reply.text
        }
    }

    private struct Result: Encodable {
        let joint: Bool
        let seconds: Double
        let output: String
        let terms: [String]?
        let degraded: Bool
    }

    @MainActor
    func testJointExtraction() async throws {
        guard ProcessInfo.processInfo.environment["OSG_RUN_CLOUD_TERM_PROBE"] == "1" else {
            throw XCTSkip("Opt in to billed gateway requests with OSG_RUN_CLOUD_TERM_PROBE=1.")
        }
        let path = URL.documentsDirectory.appending(path: "PersonalTermProbe.json")
        let input = try JSONDecoder().decode(Input.self, from: Data(contentsOf: path))
        let text = try XCTUnwrap(input.rows.first).polishInput
        let store = AppGroupStore()
        guard store.credentialSource == .managed, store.providerId == "deepseek" else {
            throw XCTSkip("Expected the managed DeepSeek configuration")
        }
        var results = [Result]()
        for joint in [false, true, true, false, false, true] {
            let upstream = store.makeClient(taskKind: .dictationPolish, requestPurpose: nil, oobeFeature: nil)
            let extractor = ExtractingClient(upstream)
            let client: any LLMClient = joint ? extractor : upstream
            let service = PolishingService(store: store, client: client)
            let start = Date()
            do {
                let outcome = try await service.polishWithOutcome(text, context: PolishContext())
                let seconds = Date().timeIntervalSince(start)
                let terms = await extractor.terms
                results.append(Result(joint: joint, seconds: seconds, output: outcome.text,
                                      terms: terms, degraded: outcome.qualityDegraded))
                print("CLOUD_TERM joint=\(joint) seconds=\(seconds) terms=\(terms ?? []) degraded=\(outcome.qualityDegraded)")
            } catch {
                XCTFail("joint=\(joint) failed: \(error)")
            }
        }
        let attachment = XCTAttachment(data: try JSONEncoder().encode(results), uniformTypeIdentifier: "public.json")
        attachment.lifetime = .keepAlways
        attachment.name = "Joint polish extraction"
        add(attachment)
    }
}

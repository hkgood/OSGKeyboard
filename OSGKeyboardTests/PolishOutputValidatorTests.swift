@testable import OSGKeyboardShared
import XCTest

final class PolishOutputValidatorTests: XCTestCase {

    func testMissingDictionaryCanonicalTermIsViolation() {
        let dictionary = PersonalDictionary(entries: [
            .init(
                term: "Kubernetes",
                aliases: ["k8s"],
                category: .productName,
                source: .manual
            )
        ])
        let violations = PolishOutputValidator.validate(
            input: "部署 k8s 集群",
            output: "部署容器集群",
            dictionary: dictionary
        )
        XCTAssertTrue(violations.contains(.missingDictionaryTerms(["Kubernetes"])))
        XCTAssertTrue(PolishOutputValidator.validate(
            input: "部署 K8s 集群", output: "部署 Kubernetes 集群。", dictionary: dictionary
        ).isEmpty)
    }

    func testNumericChangesAreRejectedWithoutRecordingValues() {
        let cases = [
            ("预算为 ¥1,250.00", "预算为 $1,250.00"),
            ("费用是三百元", "费用是三千元"),
            ("一共 125 元", "一共 125"),
            ("分别支付 30 和 50", "分别支付 50 和 30"),
            ("买两件", "买三件"),
            ("编号 001234", "编号 1234"),
            ("下降 -2.5%", "下降 2.5%"),
            ("完成百分之三十", "完成 30"),
            ("明天上午九点半", "明天下午九点半"),
            ("Meet at 3:15 PM", "Meet at 3:50 PM"),
            ("截止 2026-12-13", "截止 2026/12/14"),
            ("周三交付", "周四交付"),
            ("下周三之前给你", "本周三之前给你"),
            ("Next Monday", "Last Monday"),
            ("Send it tomorrow", "Send it today"),
            ("发布 v2.1.6", "发布 v2.1.60"),
            ("Pay $40 twice: $40", "Pay $40 twice"),
            ("订单已完成", "订单已完成 90%")
        ]
        for (input, output) in cases {
            let violations = PolishOutputValidator.validate(input: input, output: output, dictionary: .empty)
            XCTAssertEqual(violations, [.changedNumericFacts], input)
            XCTAssertEqual(violations.map(\.logLabel), ["numeric"])
        }
    }

    func testEquivalentFormattingDoesNotTriggerFallback() {
        let cases = [
            ("预算为人民币一千二百元", "预算为 ￥1,200.00。"),
            ("应付 1.5 万元", "应付 15,000 元"),
            ("Pay USD 1,250.00", "Pay $1250"),
            ("支付三十美元", "Pay thirty dollars"),
            ("增长百分之二十五", "增长 25％"),
            ("ten percent", "10%"),
            ("下午三点半开会", "Meet at 3:30 p.m."),
            ("早上九点钟", "09:00"),
            ("截止 2025/03/01", "截止二零二五年三月一日"),
            ("星期五下午三点半", "Friday 15:30"),
            ("四分之三杯面粉", "3/4 杯面粉"),
            ("发布版本 2.1.6", "发布 v2.1.6。"),
            ("I can’t attend", "I cannot attend."),
            ("我尽量参加", "我争取参加。"),
            ("下周五交付", "下个星期五交付。"),
            ("不过这次不错，一起看一下", "这次很好，一起看看。"),
            ("Notice the future", "Please note the future.")
        ]
        for (input, output) in cases {
            XCTAssertEqual(PolishOutputValidator.validate(input: input, output: output, dictionary: .empty), [], input)
        }
    }

    func testNegationAndCommitmentAreProtectedInBothDirections() {
        let cases: [(String, String, PolishViolation)] = [
            ("我不同意", "我同意", .changedNegation),
            ("还没提交", "已经提交", .changedNegation),
            ("Do not ship", "Ship", .changedNegation),
            ("We won't sign", "We will sign", .changedNegation),
            ("我尽量周五交付", "我保证周五交付", .changedCommitment),
            ("可能延期", "会延期", .changedCommitment),
            ("明天应该能完成", "明天能完成", .changedCommitment),
            ("I might attend", "I will attend", .changedCommitment),
            ("We promise to ship", "We plan to ship", .changedCommitment)
        ]
        for (input, output, violation) in cases {
            for (from, to) in [(input, output), (output, input)] {
                XCTAssertTrue(PolishOutputValidator.validate(
                    input: from, output: to, dictionary: .empty
                ).contains(violation), from)
            }
        }
    }

    func testIdentifiersArePreservedExactly() {
        let violations = PolishOutputValidator.validate(
            input: "send https://example.com/a to dev@example.com using user_id",
            output: "send it to the team",
            dictionary: .empty
        )
        XCTAssertTrue(violations.contains { violation in
            if case .missingIdentifiers(let values) = violation {
                return values.contains("https://example.com/a")
                    && values.contains("dev@example.com")
                    && values.contains("user_id")
            }
            return false
        })
    }

    func testDatesFractionsAndSlashWordsAreNotProtectedPaths() {
        let cases = [
            ("在 2025/03/01 之前完成", "在2025年3月1日之前完成"),
            ("价格是 3/4 杯面粉", "价格是四分之三杯面粉"),
            ("我给 3/5 分", "我给五分之三"),
            ("读一下 and/or 的用法", "读一下 and or 的用法")
        ]

        for (input, output) in cases {
            let violations = PolishOutputValidator.validate(
                input: input,
                output: output,
                dictionary: .empty
            )
            XCTAssertFalse(
                violations.contains {
                    if case .missingIdentifiers = $0 { return true }
                    return false
                },
                "Must not classify slash value as a protected path: \(input)"
            )
        }
    }

    func testStrongPathSignalsRemainHardProtectedIdentifiers() {
        let inputs = [
            "/usr/local/bin",
            "../Sources/App.swift",
            "Sources/Features/Auth",
            "src/user_id"
        ]
        for input in inputs {
            let violations = PolishOutputValidator.validate(
                input: "打开 \(input)",
                output: "打开对应文件",
                dictionary: .empty
            )
            XCTAssertTrue(
                violations.contains {
                    if case .missingIdentifiers(let values) = $0 {
                        return values.contains(input)
                    }
                    return false
                },
                "Expected hard path protection for \(input)"
            )
        }
    }

}

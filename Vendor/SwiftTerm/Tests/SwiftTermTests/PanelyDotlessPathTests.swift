//
//  PanelyDotlessPathTests.swift
//
//  PANELY: tests for dotless bare relative paths such as `store/out/en/`, which upstream never links.
//

import Foundation
import Testing

@testable import SwiftTerm

final class PanelyDotlessPathTests: TerminalDelegate {
    func send(source: Terminal, data: ArraySlice<UInt8>) {
    }

    /// The link at the second character of `word`, the way a hover or click would find it.
    private func link(in input: String, at word: String, validator: (@Sendable (String) -> Bool)?) -> String? {
        let terminal = Terminal(delegate: self, options: TerminalOptions(cols: max(256, input.count + 8), rows: 1))
        terminal.implicitPathValidator = validator
        terminal.feed(text: input)
        guard let range = input.range(of: word) else {
            Issue.record("word not found in input: \(word)")
            return nil
        }
        let column = input.distance(from: input.startIndex, to: range.lowerBound) + 1
        return terminal.link(at: .buffer(Position(col: column, row: 0)), mode: .explicitAndImplicit)
    }

    private static let sentence = "Dosyalar yerelde store/out/en/ ve store/out/de/ altında duruyor."

    @Test func testWithoutValidatorDotlessPathsStayPlainText() {
        // Upstream behaviour is kept when the host does not opt in.
        #expect(link(in: Self.sentence, at: "store/out/en/", validator: nil) == nil)
        #expect(link(in: "see and/or km/h", at: "and/or", validator: nil) == nil)
    }

    @Test func testExistingFolderBecomesALink() {
        let existing: Set<String> = ["store/out/en/", "store/out/de/"]
        let validator: @Sendable (String) -> Bool = { existing.contains($0) }
        #expect(link(in: Self.sentence, at: "store/out/en/", validator: validator) == "store/out/en/")
        #expect(link(in: Self.sentence, at: "store/out/de/", validator: validator) == "store/out/de/")
        // The words between the two paths are not links.
        #expect(link(in: Self.sentence, at: " ve ", validator: validator) == nil)
        #expect(link(in: Self.sentence, at: "yerelde", validator: validator) == nil)
    }

    @Test func testUnknownPathIsRejectedByTheValidator() {
        let validator: @Sendable (String) -> Bool = { $0 == "store/out/en/" }
        #expect(link(in: Self.sentence, at: "store/out/de/", validator: validator) == nil)
        #expect(link(in: "choose and/or skip", at: "and/or", validator: validator) == nil)
    }

    @Test func testTheValidatorSeesTheMatchedTextWithoutPunctuation() {
        let validator: @Sendable (String) -> Bool = { _ in true }
        #expect(link(in: "bkz. store/out/en/, sonra", at: "store/out/en/", validator: validator) == "store/out/en/")
        #expect(link(in: "(store/out/en)", at: "store/out/en", validator: validator) == "store/out/en")
        #expect(link(in: "klasör: src/main", at: "src/main", validator: validator) == "src/main")
    }

    @Test func testOtherLinksDoNotNeedTheValidator() {
        let rejectAll: @Sendable (String) -> Bool = { _ in false }
        // A dot, a scheme, a root or a `./` prefix: the upstream rules still decide.
        #expect(link(in: "open src/Main.swift now", at: "src/Main.swift", validator: rejectAll) == "src/Main.swift")
        #expect(link(in: "see https://example.com/a/b ok", at: "https://example.com/a/b", validator: rejectAll) == "https://example.com/a/b")
        #expect(link(in: "in /usr/local/bin, ok", at: "/usr/local/bin", validator: rejectAll) == "/usr/local/bin")
        #expect(link(in: "in ./store/out, ok", at: "./store/out", validator: rejectAll) == "./store/out")
    }

    @Test func testPathInsideALongerWordIsNotMatched() {
        let validator: @Sendable (String) -> Bool = { _ in true }
        // A path that continues to the left (`a.b/`) is one path; the dotless branch must not cut its tail off.
        #expect(link(in: "a.b/out/en", at: "out/en", validator: validator) != "out/en")
    }
}

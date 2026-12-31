import Foundation
import Testing

@testable import SwiftTerm

// 옵션 없는 검색은 칸을 비교하고, 대소문자를 구분하는 검색은 줄을 문자열로 바꿔 찾는다. 두 경로의 결과가 같아야 한다.
@Suite("칸 비교 검색")
struct SearchCellMatcherTests {
    private func makeTerminal(cols: Int, scrollback: Int = 50, text: String) -> Terminal {
        let (terminal, _) = TerminalTestHarness.makeTerminal(cols: cols, rows: 6, scrollback: scrollback)
        terminal.feed(text: text)
        return terminal
    }

    // 넓은 글자가 행 끝을 꽉 채우고 다음 행도 넓은 글자로 시작하면 그 글자를 빠뜨렸다.
    @Test("행 끝을 채운 넓은 글자도 찾음", arguments: [false, true])
    func wideCharacterFillingRow(caseSensitive: Bool) async throws {
        let service = SearchService(terminal: makeTerminal(cols: 4, text: "가나다라마바"))
        let options = SearchOptions(caseSensitive: caseSensitive)
        #expect(service.findAll(term: "나", options: options) == [SearchResult(term: "나", col: 2, row: 0, size: 2)])
        #expect(service.findAll(term: "라마", options: options) == [SearchResult(term: "라마", col: 2, row: 1, size: 4)])
    }

    // 넓은 글자가 들어가지 못해 비워 둔 행 끝 칸은 글자로 세지 않는다.
    @Test("다음과 이전은 이어진 줄의 모든 일치를 돎", arguments: [false, true])
    func navigation(caseSensitive: Bool) async throws {
        let service = SearchService(terminal: makeTerminal(cols: 5, text: "世ab世ab世ab世ab"))
        let options = SearchOptions(caseSensitive: caseSensitive)
        #expect((0..<5).map { _ in service.findNext(term: "ab", options: options)?.row } == [0, 1, 2, 3, 0])
        #expect((0..<5).map { _ in service.findPrevious(term: "ab", options: options)?.row } == [3, 2, 1, 0, 3])
    }

    // 이어진 행에 하나뿐인 일치에서 이전을 찾으면 결과가 사라졌다.
    @Test("하나뿐인 일치에서 이전은 제자리", arguments: [false, true])
    func previousOfOnlyMatch(caseSensitive: Bool) async throws {
        let service = SearchService(terminal: makeTerminal(cols: 5, text: "$ \r\nxxxxxab\r\n$ "))
        let options = SearchOptions(caseSensitive: caseSensitive)
        let only = SearchResult(term: "ab", col: 0, row: 2, size: 2)
        #expect(service.findNext(term: "ab", options: options) == only)
        #expect(service.findPrevious(term: "ab", options: options) == only)
    }

    // 스크롤백보다 긴 한 줄은 남아 있는 모든 행이 이어진 행이라 하나도 찾지 못했다.
    @Test("앞부분이 기록에서 밀려난 줄도 찾음", arguments: [false, true])
    func trimmedLine(caseSensitive: Bool) async throws {
        let terminal = makeTerminal(cols: 4, scrollback: 2, text: String(repeating: "ab나", count: 20))
        try #require((0..<8).allSatisfy { terminal.displayBuffer.lines[$0].isWrapped })
        let service = SearchService(terminal: terminal)
        let options = SearchOptions(caseSensitive: caseSensitive)
        #expect(service.findAll(term: "나a", options: options).map(\.row) == Array(0..<7))
        #expect((0..<9).map { _ in service.findNext(term: "b", options: options)?.row } == [0, 1, 2, 3, 4, 5, 6, 7, 0])
        #expect((0..<9).map { _ in service.findPrevious(term: "b", options: options)?.row } == [7, 6, 5, 4, 3, 2, 1, 0, 7])
    }

    // 겹치는 일치에서도 지금 일치를 다시 찾지 않는다.
    @Test("겹치는 일치의 이전", arguments: [false, true])
    func overlappingPrevious(caseSensitive: Bool) async throws {
        let service = SearchService(terminal: makeTerminal(cols: 10, text: "aab\r\naaab"))
        let options = SearchOptions(caseSensitive: caseSensitive)
        #expect((0..<3).map { _ in service.findPrevious(term: "aa", options: options)?.row } == [1, 0, 1])
    }

    // 여러 줄에 걸친 선택에서 시작하면 선택이 끝난 줄의 앞부분을 다시 보지 않았다.
    @Test("여러 줄 선택에서 다음", arguments: [false, true])
    func nextFromMultilineSelection(caseSensitive: Bool) async throws {
        let service = SearchService(terminal: makeTerminal(cols: 12, text: "\r\nababb"))
        let options = SearchOptions(caseSensitive: caseSensitive)
        let only = SearchResult(term: "abb", col: 2, row: 1, size: 3)
        #expect(service.findNext(term: "abb", options: options) == only)
        service.updateLastSelection(SearchSelection(start: Position(col: 6, row: 0), end: Position(col: 11, row: 1)))
        #expect(service.findNext(term: "abb", options: options) == only)
    }

    // 대체 화면은 폭을 줄여도 행의 칸을 남겨 둔다. 화면 밖 칸은 찾지 않는다.
    @Test("좁아진 대체 화면의 보이지 않는 칸은 제외", arguments: [false, true])
    func hiddenColumns(caseSensitive: Bool) async throws {
        let terminal = makeTerminal(cols: 20, text: "\u{1B}[?1049h\u{1B}[1;13HNEEDLE\u{1B}[2;13HNEEDLE")
        terminal.resize(cols: 10, rows: 6)
        terminal.feed(text: "\u{1B}[H\u{1B}[2Jshort\r\nstraße")
        let options = SearchOptions(caseSensitive: caseSensitive)
        let service = SearchService(terminal: terminal)
        #expect(service.findAll(term: "NEEDLE", options: options).isEmpty)
        #expect(service.findAll(term: " ", options: options).isEmpty)
        #expect(service.findAll(term: "short$", options: SearchOptions(regex: true)).count == 1)
    }

    // 폭을 줄인 자리에 걸친 넓은 글자의 뒤 칸은 화면 밖이다. 일치가 다음 행까지 이어져 다음이 멈췄다.
    @Test("좁아진 대체 화면의 끝에 걸친 넓은 글자", arguments: [false, true])
    func wideCharacterAtNarrowedEdge(caseSensitive: Bool) async throws {
        let terminal = makeTerminal(cols: 20, text: "\u{1B}[?1049h\u{1B}[1;10H가\r\n가z")
        terminal.resize(cols: 10, rows: 6)
        let service = SearchService(terminal: terminal)
        let options = SearchOptions(caseSensitive: caseSensitive)
        let matches = [SearchResult(term: "가", col: 9, row: 0, size: 1), SearchResult(term: "가", col: 0, row: 1, size: 2)]
        #expect(service.findAll(term: "가", options: options) == matches)
        #expect((0..<3).map { _ in service.findNext(term: "가", options: options) } == [matches[0], matches[1], matches[0]])
    }

    @Test("좁아진 대체 화면에서 이어진 행의 끝 글자", arguments: [false, true])
    func lastVisibleColumnOfWrappedRow(caseSensitive: Bool) async throws {
        let terminal = makeTerminal(cols: 11, text: "\u{1B}[?1049h0123456789가나")
        terminal.resize(cols: 6, rows: 6)
        let found = SearchService(terminal: terminal).findAll(term: "5", options: SearchOptions(caseSensitive: caseSensitive))
        #expect(found == [SearchResult(term: "5", col: 5, row: 0, size: 1)])
    }

    // 접으면 여러 글자가 되는 ß와 folding이 접지 않는 옛 키릴 문자는 문자열로 찾는다.
    @Test("대소문자와 표기가 달라도 같은 글자를 찾음", arguments: [
        ("Error", "eRROR"), ("é", "E\u{301}"), ("한글", "\u{1112}\u{1161}\u{11AB}\u{1100}\u{1173}\u{11AF}"),
        ("한", "하\u{11AB}"), ("ς", "Σ"), ("k", "\u{212A}"), ("ss", "ß"), ("в", "\u{1C80}"), ("👩\u{200D}💻", "👩\u{200D}💻")
    ])
    func equalCharacters(term: String, output: String) async throws {
        let service = SearchService(terminal: makeTerminal(cols: 20, text: "[\(output)]"))
        let found = try #require(service.findAll(term: term).first)
        #expect(found.col == 1)
        #expect(service.findNext(term: "]")?.col == found.col + found.size || term == "ss")
    }

    @Test("검색어의 ß도 문자열로 찾음")
    func sharpS() async throws {
        let service = SearchService(terminal: makeTerminal(cols: 20, text: "가 [SS]"))
        #expect(service.findAll(term: "ß").map(\.col) == [4])
    }

    @Test("글자의 일부만으로는 찾지 않음", arguments: [
        ("e", "é"), ("ㅎ", "한"), ("하", "한"), ("👩", "👩\u{200D}💻"), ("⚠", "⚠\u{FE0F}"), ("i", "ı"), ("a", "ａ"),
        ("개", "가\u{11C3}"), ("가", "가\u{11A7}"), ("가", "\u{1100}\u{1161}\u{11A7}")
    ])
    func partialCharacters(term: String, output: String) async throws {
        let service = SearchService(terminal: makeTerminal(cols: 20, text: "[\(output)]"))
        #expect(service.findAll(term: term).isEmpty)
        #expect(service.findNext(term: term) == nil)
    }

    // 비교기는 한자와 한글 음절을 접지 않고 그대로 비교한다.
    @Test("한자와 한글 음절은 접어도 그대로")
    func identityRanges() async throws {
        for value in [0x4E00..<0xA000, 0xAC00..<0xD7A4].joined() {
            let text = String(try #require(Unicode.Scalar(UInt32(value))))
            let folded = text.folding(options: .caseInsensitive, locale: nil)
                .decomposedStringWithCanonicalMapping.precomposedStringWithCanonicalMapping
            #expect(folded.unicodeScalars.elementsEqual(text.unicodeScalars))
        }
    }

    // 대소문자가 없는 글자만 쓰면 두 경로의 결과가 모든 화면에서 같다.
    @Test("무작위 화면에서 문자열 검색과 같은 위치", arguments: 1...8)
    func matchesStringSearch(seed: UInt64) async throws {
        let letters = ["0", "1", "-", " ", " ", "가", "나", "漢", "カ", "🚀", "⚠\u{FE0F}", "🇰🇷", "│",
                       "\u{1112}\u{1161}\u{11AB}", "한", "\u{301}", "\u{1112}"]
        let controls = ["\r\n", "\r\n", "\t", "\r", "\u{1B}[3C", "\u{1B}[2D", "\u{1B}[K", "\u{1B}[1K", "\u{1B}[41m",
                        "\u{1B}[0m", "\u{1B}[A", "\u{1B}[2X", "\u{1B}[2P", "\u{1B}[2@"]
        var random = SeededGenerator(state: seed)
        var matches = 0
        for _ in 0..<60 {
            let text = (0..<Int.random(in: 5...60, using: &random)).map { _ in
                (Int.random(in: 0..<6, using: &random) == 0 ? controls : letters).randomElement(using: &random) ?? ""
            }.joined()
            // 폭을 줄이면 커서가 있는 줄은 다시 배치되지 않고 잘리므로 커서를 빈 줄로 옮긴다.
            let terminal = makeTerminal(cols: Int.random(in: 4...16, using: &random), text: text + "\u{1B}[6H\r\n")
            terminal.resize(cols: Int.random(in: 4...16, using: &random), rows: 6)
            let service = SearchService(terminal: terminal)
            for _ in 0..<4 {
                let term = (0..<Int.random(in: 1...3, using: &random))
                    .map { _ in letters.randomElement(using: &random) ?? "" }.joined()
                let screen = Comment("\(terminal.cols)칸 화면 \(text.debugDescription)에서 \(term.debugDescription)")
                let cells = service.findAll(term: term)
                #expect(cells == service.findAll(term: term, options: SearchOptions(caseSensitive: true)), screen)
                // 다음과 이전은 위치 순서대로 모든 일치를 돌고 처음으로 돌아온다.
                service.reset()
                #expect((0...cells.count).map { _ in service.findNext(term: term) } == cells + [cells.first], screen)
                matches += cells.count
            }
        }
        #expect(matches > 0)
    }

    @Test("현재 일치의 순서와 전체 개수")
    func summary() async throws {
        let service = SearchService(terminal: makeTerminal(cols: 5, text: "世ab世ab世ab\r\nab"))
        let options = SearchOptions()
        let second = Position(col: 2, row: 1)
        #expect(service.matchSummary(term: "ab", options: options, limit: .max, current: second) == (2, 4))
        #expect(service.matchSummary(term: "ab", options: options, limit: 1, current: second) == (0, 1))
        #expect(service.matchSummary(term: "ab", options: options, limit: .max, current: nil) == (0, 4))
        #expect(service.matchSummary(term: "", options: options, limit: .max, current: second) == (0, 0))
    }

#if os(macOS) || os(iOS)
    // 찾은 직후 다른 스레드에서 출력이 들어와도 "0/2"가 되지 않는다.
    @Test("출력이 들어와도 현재 일치의 순서를 유지")
    @MainActor
    func summaryAfterOutput() async throws {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 320))
        view.feed(text: "first ab\r\nsecond ab\r\n")
        #expect(view.findNext("ab"))
        #expect(view.findNext("ab"))
        view.feed(text: "new line\r\n")
        #expect(view.searchMatchSummary("ab", limit: .max) == (2, 2))
    }

    // tmux 상태 줄처럼 화면 맨 끝 칸에서 끝나는 일치에서 다음이 멈추고, 앞 글자까지 선택됐다.
    @Test("화면 맨 끝의 일치", arguments: ["ab", "b"], [false, true])
    @MainActor
    func matchAtScreenEnd(term: String, caseSensitive: Bool) async throws {
        let options = SearchOptions(caseSensitive: caseSensitive)
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 320))
        let terminal = try #require(view.terminal)
        view.feed(text: "\u{1B}[?1049hab\r\nab\u{1B}[\(terminal.rows);\(terminal.cols - 1)Hab")
        let indices = (0..<4).map { _ in
            view.findNext(term, options: options)
            return view.searchMatchSummary(term, options: options, limit: .max).index
        }
        #expect(indices == [1, 2, 3, 1])
        #expect(view.findPrevious(term, options: options))
        #expect(view.searchMatchSummary(term, options: options, limit: .max) == (3, 3))
        #expect(view.getSelection() == term)
        let columns = SelectionService.selectedColumns(row: terminal.rows - 1, cols: terminal.cols,
                                                       start: view.selection.start, end: view.selection.end,
                                                       block: false, exclusiveEnd: false)
        #expect(columns == terminal.cols - term.count..<terminal.cols)
        view.feed(text: "\u{1B}[3;1Hnew")
        #expect(view.searchMatchSummary(term, options: options, limit: .max) == (3, 3))
    }
#endif
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state ^ (state >> 32)
    }
}

//
//  SearchEngine.swift
//  SwiftTerm
//
//  Ported from xterm.js search addon infrastructure.
//

#if !SWIFTTERM_EMBEDDED
import Foundation

struct SearchResult: Equatable {
    let term: String
    let col: Int
    let row: Int
    let size: Int
}

struct SearchSelection {
    let start: Position
    let end: Position
}

final class SearchEngine {
    private let terminal: Terminal
    private let lineCache: SearchLineCache
    private let nonWordCharacters: Set<Character> = Set(" ~!@#$%^&*()+`-=[]{}|\\;:\"',./<>?")
    private var compiledRegex: (pattern: String, caseSensitive: Bool, regex: NSRegularExpression?)?
    /// 진행 중인 검색의 칸 비교기. 검색이 끝나면 버려 읽은 줄을 메모리에 남기지 않는다.
    private var cells: SearchCellMatcher?
#if DEBUG
    /// Search entry and wrapped-parent row visits. Access under the terminal lock.
    private(set) var testingRowVisits = 0
#endif

    init (terminal: Terminal, lineCache: SearchLineCache) {
        self.terminal = terminal
        self.lineCache = lineCache
    }

    func find (term: String, startRow: Int, startCol: Int, searchOptions: SearchOptions? = nil) -> SearchResult? {
        if term.isEmpty {
            return nil
        }
        if startCol > terminal.cols {
            return nil
        }

        lineCache.initLinesCache()
        cells = SearchCellMatcher(term: term, options: searchOptions ?? SearchOptions(), terminal: terminal)
        defer { cells = nil }

        var searchPosition = SearchPosition(startCol: startCol, startRow: startRow)

        var result = findInLine(term: term, searchPosition: &searchPosition, searchOptions: searchOptions, isReverseSearch: false)
        if result == nil {
            let buffer = terminal.displayBuffer
            let maxRow = buffer.lines.count
            if startRow + 1 < maxRow {
                // A wrapped row's matches were searched for with the row its
                // line starts on.
                for y in (startRow + 1)..<maxRow where startsLine(y) {
                    searchPosition.startRow = y
                    searchPosition.startCol = 0
                    result = findInLine(term: term, searchPosition: &searchPosition, searchOptions: searchOptions, isReverseSearch: false)
                    if result != nil {
                        break
                    }
                }
            }
        }
        return result
    }

    /// The first `limit` matches, top to bottom, each starting past the end
    /// of the one before.
    func findAll (term: String, searchOptions: SearchOptions? = nil, limit: Int) -> [SearchResult] {
        var results: [SearchResult] = []
        forEachMatch(of: term, searchOptions: searchOptions, limit: limit) { results.append($0) }
        return results
    }

    /// Calls `body` with each match that ``findAll(term:searchOptions:limit:)``
    /// returns. One pass over each logical line: searching again from each
    /// match's end walked the line from its start every time.
    func forEachMatch (of term: String, searchOptions: SearchOptions? = nil, limit: Int,
                       _ body: (SearchResult) -> Void) {
        guard !term.isEmpty, limit > 0 else {
            return
        }

        lineCache.initLinesCache()
        cells = SearchCellMatcher(term: term, options: searchOptions ?? SearchOptions(), terminal: terminal)
        defer { cells = nil }

        let buffer = terminal.displayBuffer
        let options = searchOptions ?? SearchOptions()
        var count = 0
        for row in 0..<buffer.lines.count where startsLine(row) {
            if let cells, cells.load(row: row) {
                var start = 0
                while let found = cells.firstMatch(from: start) {
                    body(result(term: term, cells: found, row: row))
                    count += 1
                    if count == limit {
                        return
                    }
                    start = found.upperBound
                }
                continue
            }
            let entry = logicalLine(at: row)
            let line = entry.lineAsString
            var lower = line.startIndex
            var lowerOffset = 0
            while let found = match(of: term, in: line, from: lower, options: options, isReverseSearch: false) {
                let foundIndex = lowerOffset + line.distance(from: lower, to: found.lowerBound)
                body(result(term: options.regex ? String(line[found]) : term, at: foundIndex, row: row,
                            offsets: entry.lineOffsets))
                count += 1
                if count == limit {
                    return
                }
                lowerOffset = foundIndex + line.distance(from: found.lowerBound, to: found.upperBound)
                lower = found.upperBound
            }
        }
    }

    func findNextWithSelection (term: String, searchOptions: SearchOptions? = nil, cachedSearchTerm: String?, previousSelection: SearchSelection?) -> SearchResult? {
        if term.isEmpty {
            return nil
        }

        lineCache.initLinesCache()
        cells = SearchCellMatcher(term: term, options: searchOptions ?? SearchOptions(), terminal: terminal)
        defer { cells = nil }

        var startCol = 0
        var startRow = 0
        if let previousSelection {
            if cachedSearchTerm == term {
                startCol = previousSelection.end.col
                startRow = previousSelection.end.row
            } else {
                startCol = previousSelection.start.col
                startRow = previousSelection.start.row
            }
        }

        var searchPosition = SearchPosition(startCol: startCol, startRow: startRow)
        var result = findInLine(term: term, searchPosition: &searchPosition, searchOptions: searchOptions, isReverseSearch: false)

        let buffer = terminal.displayBuffer
        if result == nil {
            let maxRow = buffer.lines.count
            if startRow + 1 < maxRow {
                for y in (startRow + 1)..<maxRow where startsLine(y) {
                    searchPosition.startRow = y
                    searchPosition.startCol = 0
                    result = findInLine(term: term, searchPosition: &searchPosition, searchOptions: searchOptions, isReverseSearch: false)
                    if result != nil {
                        break
                    }
                }
            }
        }

        if result == nil && startRow != 0 {
            for y in 0..<startRow where startsLine(y) {
                searchPosition.startRow = y
                searchPosition.startCol = 0
                result = findInLine(term: term, searchPosition: &searchPosition, searchOptions: searchOptions, isReverseSearch: false)
                if result != nil {
                    break
                }
            }
        }

        if result == nil, let previousSelection {
            searchPosition.startRow = previousSelection.start.row
            searchPosition.startCol = 0
            result = findInLine(term: term, searchPosition: &searchPosition, searchOptions: searchOptions, isReverseSearch: false)
        }

        return result
    }

    func findPreviousWithSelection (term: String, searchOptions: SearchOptions? = nil, cachedSearchTerm: String?, previousSelection: SearchSelection?) -> SearchResult? {
        if term.isEmpty {
            return nil
        }

        lineCache.initLinesCache()
        cells = SearchCellMatcher(term: term, options: searchOptions ?? SearchOptions(), terminal: terminal)
        defer { cells = nil }

        let maxRow = terminal.displayBuffer.lines.count - 1
        var startRow = maxRow
        var startCol = terminal.cols
        let isReverseSearch = true

        var searchPosition = SearchPosition(startCol: startCol, startRow: startRow)
        var result: SearchResult?

        if let previousSelection {
            startRow = previousSelection.start.row
            startCol = previousSelection.start.col
            searchPosition.startRow = startRow
            searchPosition.startCol = startCol
            if cachedSearchTerm != term {
                result = findInLine(term: term, searchPosition: &searchPosition, searchOptions: searchOptions, isReverseSearch: false)
                if result == nil {
                    startRow = previousSelection.end.row
                    startCol = previousSelection.end.col
                    searchPosition.startRow = startRow
                    searchPosition.startCol = startCol
                }
            }
        }

        if result == nil {
            result = findInLine(term: term, searchPosition: &searchPosition, searchOptions: searchOptions, isReverseSearch: isReverseSearch)
        }

        if result == nil {
            searchPosition.startCol = max(searchPosition.startCol, terminal.cols)
            if startRow - 1 >= 0 {
                for y in stride(from: startRow - 1, through: 0, by: -1) {
                    searchPosition.startRow = y
                    result = findInLine(term: term, searchPosition: &searchPosition, searchOptions: searchOptions, isReverseSearch: isReverseSearch)
                    if result != nil {
                        break
                    }
                }
            }
        }

        if result == nil {
            // 맨 아래에서 다시 시작해 처음 논리 줄까지 본다. 그 줄은 첫 행에서 찾으므로,
            // 이어진 행에서 멈추면 그 줄에만 있는 일치로 돌아오지 못한다.
            var firstRow = min(startRow, maxRow)
            while firstRow > 0 && !startsLine(firstRow) {
                firstRow -= 1
            }
            for y in stride(from: maxRow, through: firstRow, by: -1) {
                searchPosition.startRow = y
                result = findInLine(term: term, searchPosition: &searchPosition, searchOptions: searchOptions, isReverseSearch: isReverseSearch)
                if result != nil {
                    break
                }
            }
        }

        return result
    }

    /// `row`에서 논리 줄이 시작하는지. 앞부분이 기록에서 밀려난 줄은 남아 있는 첫 행에서 시작한다.
    private func startsLine (_ row: Int) -> Bool {
        row == 0 || !terminal.displayBuffer.lines[row].isWrapped
    }

    /// Whether the match at `range` stands alone: the characters beside it,
    /// if any, are non-word characters.
    private func isWholeWord (_ range: Range<String.Index>, in line: String) -> Bool {
        let before = range.lowerBound > line.startIndex ? line[line.index(before: range.lowerBound)] : " "
        let after = range.upperBound < line.endIndex ? line[range.upperBound] : " "
        return nonWordCharacters.contains(before) && nonWordCharacters.contains(after)
    }

    /// The compiled pattern, kept for the next row and the next search.
    private func regex (for pattern: String, caseSensitive: Bool) -> NSRegularExpression? {
        if let compiledRegex, compiledRegex.pattern == pattern, compiledRegex.caseSensitive == caseSensitive {
            return compiledRegex.regex
        }
        let regex = try? NSRegularExpression(pattern: pattern, options: caseSensitive ? [] : [.caseInsensitive])
        compiledRegex = (pattern, caseSensitive, regex)
        return regex
    }

    private func findInLine (term: String, searchPosition: inout SearchPosition, searchOptions: SearchOptions? = nil, isReverseSearch: Bool = false) -> SearchResult? {
#if DEBUG
        testingRowVisits &+= 1
#endif
        let buffer = terminal.displayBuffer

        guard searchPosition.startRow >= 0 && searchPosition.startRow < buffer.lines.count else {
            return nil
        }

        if !startsLine(searchPosition.startRow) {
            if isReverseSearch {
                searchPosition.startCol += terminal.cols
                return nil
            }
            // Search the logical line from this row's place in it. A loop,
            // so a line wrapped over thousands of rows can't overflow the stack.
            repeat {
#if DEBUG
                testingRowVisits &+= 1
#endif
                searchPosition.startRow -= 1
                searchPosition.startCol += terminal.cols
            } while !startsLine(searchPosition.startRow)
        }
        let row = searchPosition.startRow
        let col = searchPosition.startCol

        if let cells, cells.load(row: row) {
            let found = isReverseSearch ? cells.lastMatch(before: col) : cells.firstMatch(from: col)
            return found.map { result(term: term, cells: $0, row: row) }
        }

        let cacheEntry = logicalLine(at: row)
        let stringLine = cacheEntry.lineAsString
        let offsets = cacheEntry.lineOffsets
        // 앞선 행의 길이는 줄 문자열에서 가져온다. 칸을 세면 넓은 글자가 들어가지 못해
        // 비워 둔 행 끝 칸까지 더해져 일치를 건너뛴다.
        let rowInLine = min(max(col, 0) / terminal.cols, offsets.count - 1)
        let offset = offsets[rowInLine] +
            bufferColsToStringOffset(startRow: row + rowInLine, cols: col - rowInLine * terminal.cols)
        let options = searchOptions ?? SearchOptions()
        let clampedOffset = min(offset, stringLine.count)
        let offsetIndex = stringLine.index(stringLine.startIndex, offsetBy: clampedOffset)

        if isReverseSearch && !options.regex && clampedOffset - term.count < 0 {
            return nil
        }
        guard let found = match(of: term, in: stringLine, from: offsetIndex, options: options,
                                isReverseSearch: isReverseSearch) else {
            return nil
        }
        let foundIndex = stringLine.distance(from: stringLine.startIndex, to: found.lowerBound)
        return result(term: options.regex ? String(stringLine[found]) : term, at: foundIndex, row: row, offsets: offsets)
    }

    /// The text of the logical line that starts at `row`, from the cache.
    private func logicalLine (at row: Int) -> LineCacheEntry {
        if let cached = lineCache.getLineFromCache(row: row) {
            return cached
        }
        let translated = lineCache.translateBufferLineToStringWithWrap(lineIndex: row, trimRight: true)
        lineCache.setLineInCache(row: row, entry: translated)
        return translated
    }

    /// The nearest match the options accept in `line`, from `index` in the
    /// search's direction. A rejected match doesn't end the search, so one
    /// search of a logical line finds what its later rows would.
    private func match (of term: String, in line: String, from index: String.Index, options: SearchOptions,
                        isReverseSearch: Bool) -> Range<String.Index>? {
        if options.regex {
            guard let regex = regex(for: term, caseSensitive: options.caseSensitive) else {
                return nil
            }
            let range = isReverseSearch ? line.startIndex..<index : index..<line.endIndex
            let accepted = { (match: NSTextCheckingResult) -> Range<String.Index>? in
                guard match.range.length > 0, let range = Range(match.range, in: line),
                      !options.wholeWord || self.isWholeWord(range, in: line) else {
                    return nil
                }
                return range
            }
            if isReverseSearch {
                return regex.matches(in: line, options: [], range: NSRange(range, in: line))
                    .reversed().lazy.compactMap(accepted).first
            }
            var found: Range<String.Index>?
            regex.enumerateMatches(in: line, options: [], range: NSRange(range, in: line)) { match, _, stop in
                if let match, let range = accepted(match) {
                    found = range
                    stop.pointee = true
                }
            }
            return found
        }
        let compareOptions: String.CompareOptions = options.caseSensitive ? [] : [.caseInsensitive]
        if isReverseSearch {
            var upper = index
            while let match = line.range(of: term, options: compareOptions.union(.backwards), range: line.startIndex..<upper) {
                if !options.wholeWord || isWholeWord(match, in: line) {
                    return match
                }
                upper = line.index(before: match.upperBound)
            }
            return nil
        }
        var lower = index
        while lower < line.endIndex, let match = line.range(of: term, options: compareOptions, range: lower..<line.endIndex) {
            if !options.wholeWord || isWholeWord(match, in: line) {
                return match
            }
            lower = line.index(after: match.lowerBound)
        }
        return nil
    }

    /// `row`에서 시작하는 논리 줄의 칸 범위에서 찾은 결과.
    private func result (term: String, cells: Range<Int>, row: Int) -> SearchResult {
        SearchResult(term: term, col: cells.lowerBound % terminal.cols,
                     row: row + cells.lowerBound / terminal.cols, size: cells.count)
    }

    /// The result for `matchTerm` found `foundIndex` characters into the
    /// logical line that starts at `row`, whose rows start at `offsets`.
    private func result (term matchTerm: String, at foundIndex: Int, row: Int, offsets: [Int]) -> SearchResult {
        var startRowOffset = 0
        while startRowOffset < offsets.count - 1 && foundIndex >= offsets[startRowOffset + 1] {
            startRowOffset += 1
        }

        var endRowOffset = startRowOffset
        while endRowOffset < offsets.count - 1 && (foundIndex + matchTerm.count) >= offsets[endRowOffset + 1] {
            endRowOffset += 1
        }

        let startColOffset = foundIndex - offsets[startRowOffset]
        let endColOffset = foundIndex + matchTerm.count - offsets[endRowOffset]
        let startColIndex = stringLengthToBufferSize(
            row: row + startRowOffset, offset: startColOffset, roundUp: false)
        let endColIndex = stringLengthToBufferSize(
            row: row + endRowOffset, offset: endColOffset, roundUp: true)
        let size = endColIndex - startColIndex + terminal.cols * (endRowOffset - startRowOffset)

        return SearchResult(term: matchTerm, col: startColIndex, row: row + startRowOffset, size: size)
    }

    private func stringLengthToBufferSize(row: Int, offset: Int,
                                          roundUp: Bool) -> Int {
        let buffer = terminal.displayBuffer
        guard row >= 0 && row < buffer.lines.count else {
            return 0
        }
        if offset == 0 {
            return 0
        }

        let line = buffer.lines[row]
        var stringOffset = 0
        var column = 0
        while column < line.count {
            let cell = line.packedView(at: column)
            let width = max(1, Int(cell.width))
            let nextStringOffset = stringOffset + cell.getText().count
            if offset < nextStringOffset {
                return roundUp ? column + width : column
            }
            if offset == nextStringOffset {
                return column + width
            }
            stringOffset = nextStringOffset
            column += width
        }
        return column
    }

    private func bufferColsToStringOffset (startRow: Int, cols: Int) -> Int {
        let buffer = terminal.displayBuffer
        var lineIndex = startRow
        var offset = 0
        var remainingCols = cols

        while remainingCols > 0 && lineIndex < buffer.lines.count {
            let line = buffer.lines[lineIndex]
            let limit = min(remainingCols, terminal.cols)
            if limit > 0 {
                var column = 0
                while column < limit {
                    let cell = line.packedView(at: column)
                    let width = max(1, Int(cell.width))
                    offset += cell.getText().count
                    column += width
                }
            }
            lineIndex += 1
            if lineIndex >= buffer.lines.count {
                break
            }
            let nextLine = buffer.lines[lineIndex]
            if !nextLine.isWrapped {
                break
            }
            remainingCols -= terminal.cols
        }

        return offset
    }
}

private struct SearchPosition {
    var startCol: Int
    var startRow: Int
}

#endif // !SWIFTTERM_EMBEDDED

//
//  SearchCellMatcher.swift
//  SwiftTerm
//
//  문자열을 만들지 않고 화면 칸에서 바로 검색어를 찾는다.
//

#if !SWIFTTERM_EMBEDDED
import Foundation

/// 옵션 없는 검색 한 번에 쓰는 칸 비교기.
///
/// 검색어와 칸의 글자를 같은 규칙으로 접은 키로 비교해, 행마다 문자열을 만들고 찾은 위치를 다시
/// 열로 바꾸는 비용을 없앤다. 키는 Foundation의 대소문자 무시 비교에서 같은 글자끼리 같다.
/// 여러 글자로 접히는 글자(`ß`)와 옆 칸에 합쳐지는 글자(따로 놓인 결합 문자)에는 이 규칙이
/// 맞지 않아 키가 없다. 그런 글자가 있는 논리 줄은 ``SearchEngine``이 문자열로 찾는다.
///
/// 호출자는 `terminal.terminalLock`을 잡고 있어야 한다.
final class SearchCellMatcher {
    /// 글자가 없는 자리: 넓은 글자의 뒤 칸, 넓은 글자가 들어가지 못해 비워 둔 행 끝 칸.
    private static let gap: UInt32 = 0
    private static let space: UInt32 = 0x20

    private let terminal: Terminal
    private var term: [UInt32] = []
    /// 논리 줄의 칸별 키. 색인은 줄의 첫 칸부터 센 칸 번호다.
    private var keys: [UInt32] = []
    /// 이미 구한 칸 내용의 키. 키가 없는 글자는 `gap`이다.
    private var known: [UInt32: UInt32] = [:]
    /// 유니코드 값 여러 개로 된 글자(이모지 묶음 등)에 유니코드 범위 밖에서 차례로 매긴 키.
    private var clusters: [String: UInt32] = [:]

    /// 검색 옵션이 있거나 검색어에 키가 없는 글자가 있으면 nil.
    init? (term: String, options: SearchOptions, terminal: Terminal) {
        self.terminal = terminal
        guard options == SearchOptions() else { return nil }
        self.term = term.map { key(of: String($0)) }
        guard !self.term.isEmpty, !self.term.contains(Self.gap) else { return nil }
    }

    /// `row`에서 시작하는 논리 줄을 읽는다. 키가 없는 글자가 있으면 false.
    func load (row: Int) -> Bool {
        let lines = terminal.displayBuffer.lines
        let cols = terminal.cols
        keys.removeAll(keepingCapacity: true)
        for row in row..<lines.count {
            let line = lines[row]
            let next = row + 1 < lines.count ? lines[row + 1] : nil
            let wraps = next?.isWrapped ?? false
            let isLoaded = line.count >= cols && line.withPackedCells { cells in
                var count = cols
                if !wraps {
                    while count > 0, cells[count - 1].isBlank { count -= 1 }
                    if count > 0, count < cols, cells[count - 1].widthState == .wide { count += 1 }
                }
                guard append(cells, count: count) else { return false }
                if wraps, cells[cols - 1].isBlank, next?.packedWidth(at: 0) == 2 {
                    keys[keys.count - 1] = Self.gap
                }
                return true
            }
            guard isLoaded, wraps else { return isLoaded }
        }
        return true
    }

    /// `start`번째 칸이나 그 뒤에서 시작하는 첫 일치.
    func firstMatch (from start: Int) -> Range<Int>? {
        keys.withUnsafeBufferPointer { keys in
            var index = max(start, 0)
            while index < keys.count {
                if keys[index] == term[0], let end = matchEnd(in: keys, from: index, limit: keys.count) {
                    return index..<end
                }
                index += 1
            }
            return nil
        }
    }

    /// `limit`번째 칸보다 앞에서 끝나는 마지막 일치.
    func lastMatch (before limit: Int) -> Range<Int>? {
        keys.withUnsafeBufferPointer { keys in
            let limit = min(limit, keys.count)
            var index = limit - 1
            while index >= 0 {
                if keys[index] == term[0], let end = matchEnd(in: keys, from: index, limit: limit) {
                    return index..<end
                }
                index -= 1
            }
            return nil
        }
    }

    private func matchEnd (in keys: UnsafeBufferPointer<UInt32>, from start: Int, limit: Int) -> Int? {
        var index = start
        for key in term {
            while index < limit, keys[index] == Self.gap { index += 1 }
            guard index < limit, keys[index] == key else { return nil }
            index += 1
        }
        while index < keys.count, keys[index] == Self.gap { index += 1 }
        return index
    }

    private func append (_ cells: UnsafeBufferPointer<PackedCell>, count: Int) -> Bool {
        let base = keys.count
        keys.append(contentsOf: repeatElement(Self.gap, count: count))
        return keys.withUnsafeMutableBufferPointer { keys in
            for index in 0..<count {
                let cell = cells[index]
                if !cell.isBlank {
                    let key = key(of: cell)
                    guard key != Self.gap else { return false }
                    keys[base + index] = key
                } else if index == 0 || cells[index - 1].widthState != .wide {
                    keys[base + index] = Self.space
                }
            }
            return true
        }
    }

    @inline(__always)
    private func key (of cell: PackedCell) -> UInt32 {
        let content = cell.content
        if cell.contentTag == .codepoint {
            if content < 0x80 {
                return content &- 0x41 < 26 ? content | 0x20 : content
            }
            // 한자와 한글 음절은 접어도 그대로다.
            if content &- 0x4e00 < 0x5200 || content &- 0xac00 < 11_172 {
                return content
            }
        }
        // 묶음 번호와 유니코드 값이 겹치지 않게 태그까지 색인에 넣는다.
        let index = UInt32(truncatingIfNeeded: cell.rawValue & (PackedCell.contentTagMask | PackedCell.contentMask))
        if let key = known[index] {
            return key
        }
        let key = key(of: terminal.displayBuffer.cellArena.text(for: cell))
        known[index] = key
        return key
    }

    private func key (of text: String) -> UInt32 {
        // 완성형 음절에 종성 자모가 따로 붙은 글자는 한 번 풀어야 합쳐진다.
        let caseFolded = text.folding(options: .caseInsensitive, locale: nil)
        let folded = caseFolded.decomposedStringWithCanonicalMapping.precomposedStringWithCanonicalMapping
        // Foundation은 옛한글 종성 일부를 다른 음절로 합친다.
        guard folded == caseFolded else { return Self.gap }
        // 이어 붙여도 두 글자로 남아야 옆 칸과 합쳐지지 않는 글자다.
        guard folded.count == 1, (text + text).count == 2 else { return Self.gap }
        if folded.unicodeScalars.count == 1, let scalar = folded.unicodeScalars.first {
            // 옛 키릴 문자는 folding이 그대로 두지만 Foundation의 찾기는 지금 쓰는 글자와 같게 본다.
            return 0x1c80...0x1c88 ~= scalar.value ? Self.gap : scalar.value
        }
        if let key = clusters[folded] {
            return key
        }
        let key = 0x11_0000 + UInt32(clusters.count)
        clusters[folded] = key
        return key
    }
}

private extension PackedCell {
    /// 글자가 없는 칸. 배경색만 있는 칸도 포함한다.
    @inline(__always)
    var isBlank: Bool {
        switch contentTag {
        case .codepoint: return content == 0
        case .grapheme: return false
        case .backgroundPalette, .backgroundRGB: return true
        }
    }
}

#endif // !SWIFTTERM_EMBEDDED

#if os(iOS)
import Testing
import UIKit
@testable import SwiftTerm

@Suite("로컬 선택 모드", .serialized)
@MainActor
struct IOSSelectionModeTests {
    private final class Touch: UITouch {
        var point = CGPoint.zero
        override func location(in view: UIView?) -> CGPoint { point }
    }

    private final class Pan: SelectionPanGestureRecognizer {
        var point = CGPoint.zero
        var testState = UIGestureRecognizer.State.possible
        override var state: UIGestureRecognizer.State {
            get { testState }
            set { testState = newValue }
        }
        override func location(in view: UIView?) -> CGPoint { point }
    }

    // 드래그로 인식될 때는 이미 옆 칸에 와 있어도 눌린 칸의 글자를 빠뜨리지 않는다.
    // 첫 칸이 아닌 곳을 눌러, 눌린 지점을 기억하지 못하면 실패하게 한다.
    @Test("드래그는 눌린 칸부터 선택")
    func pressedCell() async throws {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 320))
        view.feed(text: "SELECT 한글 TEXT")
        view.isSelectingText = true
        let cell = view.cellDimension
        let y = 0.5 * cell.height
        let pan = Pan(target: nil, action: nil)
        view.addGestureRecognizer(pan)
        let touch = Touch()
        touch.point = CGPoint(x: 1.5 * cell.width, y: y)
        pan.touchesBegan([touch], with: UIEvent())
        pan.point = CGPoint(x: 3.5 * cell.width, y: y)
        pan.testState = .began
        view.panSelectionHandler(pan)
        #expect(view.getSelection() == "EL")
        pan.point = CGPoint(x: 16.1 * cell.width, y: y)
        pan.testState = .changed
        view.panSelectionHandler(pan)
        #expect(view.getSelection() == "ELECT 한글 TEXT")
    }

    // 실제 셀 좌표 변환으로 부분 선택하고 원격 마우스 모드와 무관하게 입력을 차단한다.
    @Test("첫 드래그로 한글 부분 선택", arguments: ["", "\u{1b}[?1000h\u{1b}[?1006h", "\u{1b}[?1049h"])
    func selection(modes: String) async throws {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 320))
        view.feed(text: modes + "앞 한글 뒤")
        view.isSelectingText = true
        #expect(view.panSelectionGesture != nil)
        #expect(view.panGestureRecognizer.minimumNumberOfTouches == 2)
        #expect(!view.forwardTap(at: CGPoint(x: 8, y: 8)))
        let cell = view.cellDimension
        view.beginLocalSelection(at: CGPoint(x: 3.1 * cell.width, y: 0.5 * cell.height))
        view.extendLocalSelection(to: CGPoint(x: 7.1 * cell.width, y: 0.5 * cell.height))
        #expect(view.getSelection() == "한글")
        let clipboard = UIPasteboard.general.string
        defer { UIPasteboard.general.string = clipboard }
        view.copy(nil)
        #expect(UIPasteboard.general.string == "한글")
        #expect(view.getSelection() == nil)
        #expect(view.panSelectionGesture != nil)
        view.beginLocalSelection(at: CGPoint(x: 0.1 * cell.width, y: 0.5 * cell.height))
        view.extendLocalSelection(to: CGPoint(x: 2.1 * cell.width, y: 0.5 * cell.height))
        #expect(view.getSelection() == "앞")
        view.isSelectingText = false
        #expect(view.panSelectionGesture == nil)
        #expect(view.getSelection() == nil)
        #expect(view.allowMouseReporting)
    }

    // 선택 종료 후 마우스 추적 여부에 맞는 기존 스크롤 제스처로 복귀한다.
    @Test("원격 보고 설정 보존", arguments: [true, false])
    func restoration(reports: Bool) async throws {
        let view = TerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 320))
        view.allowMouseReporting = reports
        view.isSelectingText = true
        view.isSelectingText = false
        #expect(view.allowMouseReporting == reports)
        #expect(view.panGestureRecognizer.minimumNumberOfTouches == 1)
    }
}
#endif

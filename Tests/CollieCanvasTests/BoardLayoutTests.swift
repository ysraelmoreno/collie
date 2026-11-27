import CoreGraphics
import Testing
@testable import CollieCanvas

private func ctx(_ id: String, _ content: CGRect?) -> BoardLayout.Context { .init(id: id, content: content) }
private func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }

@Suite struct BoardLayoutTests {
    @Test func secondStartsAfterFirstPlusGap() {
        let b = BoardLayout.stack([ctx("a", r(0, 0, 640, 400)), ctx("b", r(0, 0, 640, 400))], width: 1200)
        #expect(b[0].rect.minY == 0)
        #expect(b[0].rect.height == 480)   // header 48 + pad 16 + 400 + pad 16
        #expect(b[1].rect.minY == b[0].rect.height + 34)
    }

    @Test func heightComesFromContent() {
        let b = BoardLayout.stack([ctx("a", r(0, 0, 640, 300)), ctx("b", r(0, 0, 640, 700))], width: 1200)
        #expect(b[1].rect.height > b[0].rect.height)
        #expect(b[1].rect.height - b[0].rect.height == 400)
        #expect(b.allSatisfy { $0.rect.width == 1200 && $0.rect.minX == 0 })
    }

    @Test func emptyContextIsEmptyHeightWithZeroShift() {
        let b = BoardLayout.stack([ctx("a", nil), ctx("null", .null), ctx("nan", r(.nan, 0, 10, 10))], width: 800)
        for x in b {
            #expect(x.rect.height == 200)
            #expect(x.shift == .zero)
            let finite = [x.rect.minX, x.rect.minY, x.rect.width, x.rect.height].allSatisfy(\.isFinite)
            #expect(finite)
        }
        #expect(b[1].rect.minY == 234 && b[2].rect.minY == 468)
    }

    @Test func growingOneMovesOnlyTheBoardsBelow() {
        let before = BoardLayout.stack([ctx("0", r(0, 0, 640, 400)), ctx("1", r(100, 100, 640, 400)), ctx("2", r(0, 0, 300, 300))], width: 1200)
        let after = BoardLayout.stack([ctx("0", r(0, 0, 640, 400)), ctx("1", r(100, 100, 640, 650)), ctx("2", r(0, 0, 300, 300))], width: 1200)
        #expect(after[0] == before[0])
        #expect(after[1].rect.minY == before[1].rect.minY && after[1].shift == before[1].shift)
        #expect(after[1].rect.height - before[1].rect.height == 250)
        #expect(after[2].rect.minY - before[2].rect.minY == 250)
        #expect(after[2].shift.height - before[2].shift.height == 250)
        #expect(after[2].shift.width == before[2].shift.width)
    }

    @Test func orderIsKept() {
        let ids = ["base", "z", "a", "m"]
        let b = BoardLayout.stack(ids.map { ctx($0, r(0, 0, 100, 100)) }, width: 500)
        #expect(b.map(\.id) == ids.map { AnyHashable($0) })
        #expect(zip(b, b.dropFirst()).allSatisfy { $0.rect.maxY < $1.rect.minY })
    }

    @Test func noTwoBoardsOverlap() {
        // fixed sizes, no clock randomness: every pair, with the gap in between
        let sizes: [CGRect?] = [r(0, 0, 10, 10), nil, r(-500, -500, 2000, 1500), r(30, 30, 640, 1), nil, r(0, 0, 640, 400), r(9e5, 9e5, 1, 1)]
        let b = BoardLayout.stack(sizes.enumerated().map { ctx("\($0.offset)", $0.element) }, width: 1000)
        for i in b.indices { for j in b.indices where i < j {
            #expect(!b[i].rect.intersects(b[j].rect))
            #expect(b[j].rect.minY - b[i].rect.maxY >= 34)
        } }
    }

    @Test func farOrNegativeContentIsBroughtIntoTheBoard() {
        let neg = r(-300, -900, 640, 400), far = r(50_000, 80_000, 640, 400)
        let b = BoardLayout.stack([ctx("neg", neg), ctx("far", far)], width: 1200)
        for (board, c) in zip(b, [neg, far]) {
            let drawn = c.offsetBy(dx: board.shift.width, dy: board.shift.height)
            #expect(drawn.origin == CGPoint(x: board.rect.minX + 16, y: board.rect.minY + 48 + 16))
            #expect(board.rect.contains(drawn))
        }
    }

    @Test func idempotent() {
        let input = [ctx("a", r(5, 7, 640, 400)), ctx("b", nil), ctx("c", r(-1, -2, 300, 500))]
        #expect(BoardLayout.stack(input, width: 900) == BoardLayout.stack(input, width: 900))
    }

    @Test func oneContextIsOneBoardAtZero() {
        let b = BoardLayout.stack([ctx("only", r(200, 300, 640, 400))], width: 1000)
        #expect(b.count == 1)
        #expect(b[0].rect == r(0, 0, 1000, 480))
        #expect(b[0].shift == CGSize(width: -184, height: -236))
    }

    @Test func customGapAndHeader() {
        let b = BoardLayout.stack([ctx("a", r(0, 0, 10, 100)), ctx("b", nil)], width: 300, gap: 10, header: 20, pad: 5, emptyHeight: 50)
        #expect(b[0].rect.height == 130)   // 20 + 5 + 100 + 5
        #expect(b[1].rect == r(0, 140, 300, 50))
    }
}

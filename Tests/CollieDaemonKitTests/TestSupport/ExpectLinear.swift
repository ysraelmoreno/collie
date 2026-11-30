import Testing

/// ci-perf p1-3: a performance test proves growth, not speed. Times `run(small)` and `run(small * factor)` interleaved
/// (load hits both sizes alike), best of 3 each, and expects `big / max(small, floor) <= maxRatio`. With 8x and a 24
/// ceiling linear gives ~8 and quadratic ~64; `floor` keeps noise on a tiny small run from being divided by.
func expectLinear(small: Int, factor: Int = 8, maxRatio: Double = 24, floor: Duration = .milliseconds(5),
                  sourceLocation: SourceLocation = #_sourceLocation, _ run: (Int) async throws -> Void) async rethrows {
    let clock = ContinuousClock()
    var bestSmall = Duration.seconds(1_000_000), bestBig = Duration.seconds(1_000_000)
    for _ in 0..<3 {
        var t = clock.now; try await run(small); bestSmall = min(bestSmall, clock.now - t)
        t = clock.now; try await run(small * factor); bestBig = min(bestBig, clock.now - t)
    }
    #expect(bestBig / max(bestSmall, floor) <= maxRatio, "\(factor)x: \(bestBig) vs \(bestSmall)", sourceLocation: sourceLocation)
}

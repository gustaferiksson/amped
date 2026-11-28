import XCTest

@MainActor
final class LatestWinsQueueTests: XCTestCase {
    func testRequestsRunOneAtATimeInOrder() async {
        var log: [String] = []
        let queue = LatestWinsQueue<Int> { request in
            log.append("start \(request)")
            try? await Task.sleep(for: .milliseconds(20))
            log.append("end \(request)")
        }

        queue.submit(1)
        while log.isEmpty { await Task.yield() }
        await queue.submit(2).value

        XCTAssertEqual(log, ["start 1", "end 1", "start 2", "end 2"])
    }

    func testRequestSupersededBeforeItStartsIsSkipped() async {
        var started: [Int] = []
        let queue = LatestWinsQueue<Int> { request in
            started.append(request)
            try? await Task.sleep(for: .milliseconds(20))
        }

        queue.submit(1)
        while started.isEmpty { await Task.yield() }
        queue.submit(2)
        await queue.submit(3).value

        XCTAssertEqual(started, [1, 3])
    }

    func testWaitUntilIdleCompletesAfterInFlightWork() async {
        var finished = false
        let queue = LatestWinsQueue<Int> { _ in
            try? await Task.sleep(for: .milliseconds(20))
            finished = true
        }

        queue.submit(1)
        await queue.waitUntilIdle()

        XCTAssertTrue(finished)
        XCTAssertEqual(queue.pending, 0)
    }
}

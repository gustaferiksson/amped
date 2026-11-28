@MainActor
final class LatestWinsQueue<Request> {
    private let work: (Request) async -> Void
    private var tail: Task<Void, Never>?
    private var latestID = 0
    private(set) var pending = 0

    init(work: @escaping (Request) async -> Void) {
        self.work = work
    }

    @discardableResult
    func submit(_ request: Request) -> Task<Void, Never> {
        latestID += 1
        let id = latestID
        let previous = tail
        pending += 1

        let task = Task {
            await previous?.value
            defer { pending -= 1 }
            guard id == latestID else { return }
            await work(request)
        }
        tail = task
        return task
    }

    func waitUntilIdle() async {
        await tail?.value
    }
}

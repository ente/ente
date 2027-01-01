enum PhotoSize {
    static let onDevice = 240
    static let full = 1200
    static let zoomed = 3000
    static let rungs = [full, 480, onDevice, 160]

    static func tile(columns: Int) -> Int {
        columns >= 8 ? 160 : columns >= 5 ? onDevice : columns >= 3 ? 480 : full
    }
}

struct PhotoLoad {
    struct Step: Equatable {
        let pixels: Int
        let network: Bool
        let pause: Int
    }

    enum Outcome { case sharp, standIn, notOnDevice }

    private(set) var loaded: Int
    var target: Int
    private var triedOnDevice: Int
    let opened: Int
    let settle: Bool
    var wait: Bool

    init(loaded: Int, target: Int, opened: Int, settle: Bool, wait: Bool = true) {
        self.loaded = loaded
        self.target = target
        triedOnDevice = loaded
        self.opened = opened
        self.settle = settle
        self.wait = wait
    }

    func next(showing: Bool) -> Step? {
        guard loaded < target else { return nil }
        let onDevice = min(target, PhotoSize.onDevice)
        if triedOnDevice < onDevice {
            return Step(
                pixels: onDevice, network: false, pause: settle && wait && showing ? 80 : 0)
        }
        guard !settle || target > PhotoSize.onDevice else { return nil }
        return Step(
            pixels: loaded < opened && target > opened ? opened : target, network: true,
            pause: settle && wait ? 250 : 0)
    }

    mutating func took(_ step: Step, _ outcome: Outcome) -> Bool {
        if !step.network { triedOnDevice = step.pixels }
        if outcome == .sharp { loaded = step.pixels }
        return outcome == .sharp || !step.network
    }
}

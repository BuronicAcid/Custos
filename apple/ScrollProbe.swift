#if os(iOS) && targetEnvironment(simulator)
import SwiftUI
import QuartzCore

// XCTest sometimes returns no scroll signposts on the simulator. Sample only
// the main run loop of the isolated catalog test, never a real library.
@MainActor
final class CatalogScrollProbe {
    static let shared = CatalogScrollProbe()
    private var link: CADisplayLink?
    private var timings = [[Double]]()
    private var previous: CFTimeInterval?
    private init() {}

    func update(_ phase: ScrollPhase) {
        if phase == .interacting && link == nil {
            timings.append([])
            let display = CADisplayLink(target: self, selector: #selector(tick))
            display.add(to: .main, forMode: .common)
            link = display
        } else if phase == .idle, let display = link {
            display.invalidate()
            link = nil
            previous = nil
            let output = Library.root.appendingPathComponent("scroll-intervals.json")
            try? JSONEncoder().encode(timings).write(to: output, options: .atomic)
        }
    }

    @objc private func tick(_ display: CADisplayLink) {
        if let previous {
            timings[timings.count - 1].append((display.timestamp - previous) * 1000)
        }
        previous = display.timestamp
    }
}
#endif

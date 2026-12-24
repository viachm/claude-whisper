/// Decides whether a capture of the call window is worth keeping: a new slide or page, not the
/// same picture again, not a picture still changing, and not the participants' live video.
///
/// It looks at a 64×36 grayscale copy of each capture, cell by cell. Cells that keep changing
/// (video tiles, a ticking clock) are left out; a frame is saved when enough of the other cells
/// differ from every frame saved so far and the picture has stopped moving, so going back to a page
/// kept earlier (after a look at the call, say) doesn't keep it again. The frame must also show
/// real content (text, edges) outside the video, so an empty screen isn't kept. For a call
/// window the first settled frame is the call itself (the gallery of faces): it is not kept, and
/// neither is any later frame that looks like it again (a screen share ended). No AppKit, so it
/// runs in the tests.
struct ShotDetector {
    static let width = 64
    static let height = 36
    static let cells = width * height

    /// A cell changed when its brightness moved by more than this (of 255).
    static let changeDelta = 12
    /// Of the cells that hold still, the share that must differ from the last saved frame.
    static let saveFraction = 0.04
    /// Of the cells that hold still, the most that may still differ from the previous frame.
    static let settleFraction = 0.01
    /// A cell is volatile when it changed in this many of its last `volatileWindow` comparisons.
    static let volatileChanges = 3
    static let volatileWindow = 8
    /// Comparisons before anything is saved, to learn which cells move.
    static let learnComparisons = 3
    /// With nothing saved yet: a cell shows detail when it differs from a still neighbour by more
    /// than this, and at least `contentFraction` of the still cells must.
    static let detailDelta = 24
    static let contentFraction = 0.05
    /// Fewer still cells than this share of the grid: nothing to judge (all video).
    static let minStableFraction = 0.2

    /// The frames kept since this window was chosen.
    private var saved: [[UInt8]] = []
    /// For a call window: its own picture, never kept.
    private var skipsFirst = false
    private var callPicture: [UInt8]?
    private var previous: [UInt8]?
    /// Per cell, whether it changed in each of the last comparisons (lowest bit = latest).
    private var history = [UInt8](repeating: 0, count: cells)
    private var comparisons = 0

    /// Feeds one capture's grid (`cells` values, row by row); true when it should be saved.
    mutating func add(_ grid: [UInt8]) -> Bool {
        guard grid.count == Self.cells else { return false }
        defer { previous = grid }
        guard let previous else { return false }
        let window = UInt8((1 << Self.volatileWindow) - 1)
        var moved = [Bool](repeating: false, count: Self.cells)
        for i in 0..<Self.cells {
            moved[i] = abs(Int(grid[i]) - Int(previous[i])) > Self.changeDelta
            history[i] = ((history[i] << 1) | (moved[i] ? 1 : 0)) & window
        }
        comparisons += 1
        guard comparisons >= Self.learnComparisons else { return false }

        let still = (0..<Self.cells).map { history[$0].nonzeroBitCount < Self.volatileChanges }
        let stillCount = still.filter { $0 }.count
        guard Double(stillCount) >= Self.minStableFraction * Double(Self.cells) else { return false }
        let moving = (0..<Self.cells).filter { still[$0] && moved[$0] }.count
        guard Double(moving) < Self.settleFraction * Double(stillCount) else { return false }

        if skipsFirst, callPicture == nil {
            callPicture = grid
            return false
        }
        func differs(from other: [UInt8]) -> Bool {
            let changed = (0..<Self.cells).filter { still[$0] && abs(Int(grid[$0]) - Int(other[$0])) > Self.changeDelta }.count
            return Double(changed) >= Self.saveFraction * Double(stillCount)
        }
        if saved.contains(where: { !differs(from: $0) }) { return false }
        if let callPicture, !differs(from: callPicture) { return false }
        guard Double(detail(grid, still: still)) >= Self.contentFraction * Double(stillCount) else { return false }
        saved.append(grid)
        return true
    }

    /// Still cells that differ from the still cell to their right or below: text and edges.
    private func detail(_ grid: [UInt8], still: [Bool]) -> Int {
        var count = 0
        for y in 0..<Self.height {
            for x in 0..<Self.width {
                let i = y * Self.width + x
                guard still[i] else { continue }
                let right = x + 1 < Self.width && still[i + 1] && abs(Int(grid[i]) - Int(grid[i + 1])) > Self.detailDelta
                let below = y + 1 < Self.height && still[i + Self.width]
                    && abs(Int(grid[i]) - Int(grid[i + Self.width])) > Self.detailDelta
                if right || below { count += 1 }
            }
        }
        return count
    }

    /// Another window: forget everything. `skipsFirst` for a call window (see above).
    mutating func restart(skipsFirst: Bool = false) {
        resume()
        saved = []
        callPicture = nil
        self.skipsFirst = skipsFirst
    }

    /// Capturing stopped for a while (the window was hidden): learn what moves again, but keep
    /// the saved frames so the same slide isn't saved twice.
    mutating func resume() {
        previous = nil
        history = [UInt8](repeating: 0, count: Self.cells)
        comparisons = 0
    }
}

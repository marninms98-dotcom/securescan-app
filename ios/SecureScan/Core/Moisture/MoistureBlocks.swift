//
//  MoistureBlocks.swift
//  SecureScan
//
//  The moisture map as it is drawn (docs/MOISTURE.md "How the map is drawn"): 3 cm blocks
//  on the floor and on each wall face, in eight wetness steps, strongest at the leak and
//  fading as the water travels from it, reshaped by the readings. Same rule as the plan
//  editor (web/editor.html heatTiles / emphasis) and the AR walk-through.
//
//  - MoistResult.travelDistance(): how far the water travelled to each cell from the
//    leak, along the model's own links (down the wall, out under the plate, across the floor).
//  - MoistBlocks.build: the blocks of a solved model, each with its travel distance, so the
//    camera can play the spill out from the leak.
//  Foundation + simd only - unit tested.
//

import Foundation
import simd

extension MoistResult {
    /// Metres the water travelled from the nearest source cell to each cell (infinity: not reached
    /// or no source). Dijkstra over the grid's links, cell centre to cell centre in 3D.
    func travelDistance() -> [Double] {
        let g = grid, n = g.count
        var d = Array(repeating: Double.infinity, count: n)
        guard n > 0 else { return d }
        func p3(_ i: Int) -> SIMD3<Double> {
            let c = g.cells[i]
            return SIMD3(c.pos.x, c.pos.y, c.surface == .floor ? 0 : c.z)
        }
        var heap = MoistMinHeap()
        for s in sources {
            guard let loc = s.loc, let i = loc.cell(in: g), i >= 0, i < n else { continue }
            d[i] = 0
            heap.push(0, i)
        }
        while let top = heap.pop() {
            let di = top.0, i = top.1
            if di > d[i] + 1e-12 { continue }
            let pi = p3(i)
            for q in g.inStart[i]..<g.inStart[i + 1] {
                let j = g.inFrom[q]
                let nd = di + simd_length(pi - p3(j))
                if nd < d[j] - 1e-12 { d[j] = nd; heap.push(nd, j) }
            }
        }
        return d
    }
}

/// A binary min-heap of (key, cell).
struct MoistMinHeap {
    private var keys: [Double] = []
    private var vals: [Int] = []
    var isEmpty: Bool { keys.isEmpty }

    mutating func push(_ k: Double, _ v: Int) {
        keys.append(k); vals.append(v)
        var i = keys.count - 1
        while i > 0 {
            let p = (i - 1) / 2
            guard keys[p] > keys[i] else { break }
            keys.swapAt(p, i); vals.swapAt(p, i)
            i = p
        }
    }

    mutating func pop() -> (Double, Int)? {
        guard let k0 = keys.first, let v0 = vals.first else { return nil }
        let last = keys.count - 1
        keys.swapAt(0, last); vals.swapAt(0, last)
        keys.removeLast(); vals.removeLast()
        var i = 0
        while true {
            let l = 2 * i + 1, r = l + 1
            var m = i
            if l < keys.count && keys[l] < keys[m] { m = l }
            if r < keys.count && keys[r] < keys[m] { m = r }
            if m == i { break }
            keys.swapAt(m, i); vals.swapAt(m, i)
            i = m
        }
        return (k0, v0)
    }
}

/// One surface's blocks: a floor (plan x, y) or a wall face (metres along a -> b, height).
struct MoistBlockLayer: Equatable {
    enum Surface: Equatable {
        /// One room's floor (nil: outside every room), so a wall can hide it from the camera.
        case floor(roomId: String?)
        case face(wallId: String, side: MoistSide)
    }
    struct Block: Equatable {
        /// Lower-left corner (floor: plan x, y; face: along, height) and the block's size.
        var origin: MoistVec
        var size: Double
        /// 0 ..< MoistBlocks.steps.count: how wet it is drawn.
        var level: Int
        /// Metres the water travelled to get here (infinity: no source).
        var travel: Double
    }
    var surface: Surface
    var blocks: [Block]
}

enum MoistBlocks {
    /// 3 cm blocks, eight wetness steps (the plan editor's TILE_STEPS).
    static let tile = 0.03
    static let steps: [Double] = [0.07, 0.12, 0.18, 0.25, 0.33, 0.42, 0.53, 0.66]
    /// How fast the map fades with the distance the water travelled from the leak (metres).
    static let sourceFall = 1.2
    /// At most this many blocks per surface; past it the blocks grow (a big wet floor on a phone).
    static let maxBlocks = 2500

    static func level(_ v: Double) -> Int {
        var k = -1
        for (i, s) in steps.enumerated() where v >= s { k = i }
        return k
    }

    /// Strongest at the leak, fading with the distance the water travelled; a reading keeps its
    /// own spot strong. Without a source, the readings alone.
    static func emphasis(travel: Double, toReading dr: Double, hasSource: Bool) -> Double {
        guard hasSource else { return 0.4 + 0.6 * exp(-(dr / 2) * (dr / 2)) }
        let fromLeak = travel.isFinite ? exp(-travel / sourceFall) : 0
        return 0.3 + 0.7 * max(fromLeak, 0.6 * exp(-(dr / 1.2) * (dr / 1.2)))
    }

    /// A 3 x 3 smoothing of a field (cells < 0 are outside and kept as they are).
    static func smooth(_ v: [Double], nx: Int, ny: Int) -> [Double] {
        var out = v
        for j in 0..<ny {
            for i in 0..<nx {
                let k = j * nx + i
                guard v[k] >= 0 else { continue }
                var s = 0.0, n = 0.0
                for b in -1...1 {
                    for a in -1...1 {
                        let x = i + a, y = j + b
                        guard x >= 0, y >= 0, x < nx, y < ny, v[y * nx + x] >= 0 else { continue }
                        let wt = (a != 0 || b != 0) ? 1.0 : 2.0
                        s += v[y * nx + x] * wt; n += wt
                    }
                }
                out[k] = s / n
            }
        }
        return out
    }

    /// The field at (x, y) in cell units, bilinear between the cells that are inside; nil outside.
    static func sample(_ v: [Double], inside: [Bool], nx: Int, ny: Int, x: Double, y: Double) -> Double? {
        let ci = Int(floor(x)), cj = Int(floor(y))
        guard ci >= 0, cj >= 0, ci < nx, cj < ny, inside[cj * nx + ci] else { return nil }
        let i0 = Int(floor(x - 0.5)), j0 = Int(floor(y - 0.5))
        let fx = x - 0.5 - Double(i0), fy = y - 0.5 - Double(j0)
        var s = 0.0, ws = 0.0
        for (a, b, wt) in [(0, 0, (1 - fx) * (1 - fy)), (1, 0, fx * (1 - fy)), (0, 1, (1 - fx) * fy), (1, 1, fx * fy)] {
            let i = i0 + a, j = j0 + b
            guard wt > 0, i >= 0, j >= 0, i < nx, j < ny, inside[j * nx + i] else { continue }
            s += v[j * nx + i] * wt; ws += wt
        }
        return ws > 0 ? s / ws : nil
    }

    /// The blocks of a solved model: the floor, then each wall face with any damp on it.
    static func build(_ r: MoistResult) -> [MoistBlockLayer] {
        let g = r.grid
        let travel = r.travelDistance()
        let hasSource = r.sources.contains { $0.loc != nil }
        // Where the readings are: floor spots (wall readings count at their foot too) and face spots.
        var floorSpots: [MoistVec] = []
        var faceSpots: [(wall: String, side: MoistSide, along: Double, z: Double)] = []
        for rd in r.input.readings where rd.kind == .reading && rd.value != nil {
            floorSpots.append(rd.pos)
            if let wid = rd.wallId, let w = r.input.walls.first(where: { $0.id == wid }), let sd = rd.side, sd != .cavity {
                faceSpots.append((wid, sd, w.along(rd.pos), rd.height ?? 0.3))
            }
        }
        var out: [MoistBlockLayer] = []

        // The floor.
        if g.nx > 0 && g.ny > 0 {
            let nx = g.nx, ny = g.ny
            var wet = Array(repeating: -1.0, count: nx * ny)
            var prov = Array(repeating: MoistProvenance.estimated, count: nx * ny)
            var tr = Array(repeating: Double.infinity, count: nx * ny)
            var room = Array(repeating: -1, count: nx * ny)
            for i in 0..<g.count where g.cells[i].surface == .floor {
                let c = g.cells[i], k = c.row * nx + c.col
                wet[k] = r.wetness[i]; prov[k] = r.provenance[i]; tr[k] = travel[i]; room[k] = c.room
            }
            let sm = smooth(wet, nx: nx, ny: ny)
            var shown = Array(repeating: 0.0, count: nx * ny)
            for k in 0..<(nx * ny) where wet[k] > 0 {
                if prov[k] == .scoper { shown[k] = wet[k]; continue }
                let p = g.origin + MoistVec(Double(k % nx) + 0.5, Double(k / nx) + 0.5) * g.h
                let dm = floorSpots.reduce(9.0) { min($0, simd_length($1 - p)) }
                shown[k] = max(0, sm[k]) * emphasis(travel: tr[k], toReading: dm, hasSource: hasSource)
            }
            let inside = wet.map { $0 >= 0 }
            let blocks = tiles(width: Double(nx) * g.h, height: Double(ny) * g.h, snap: g.origin) { x, y in
                let fx = (x - g.origin.x) / g.h, fy = (y - g.origin.y) / g.h
                guard let v = sample(shown, inside: inside, nx: nx, ny: ny, x: fx, y: fy) else { return nil }
                let ci = min(nx - 1, max(0, Int(fx))), cj = min(ny - 1, max(0, Int(fy)))
                return (v, tr[cj * nx + ci])
            }
            var byRoom: [Int: [MoistBlockLayer.Block]] = [:]
            for b in blocks {
                let c = b.origin + MoistVec(b.size / 2, b.size / 2)
                let ci = min(nx - 1, max(0, Int((c.x - g.origin.x) / g.h))), cj = min(ny - 1, max(0, Int((c.y - g.origin.y) / g.h)))
                byRoom[room[cj * nx + ci], default: []].append(b)
            }
            for ri in byRoom.keys.sorted() {
                let id = ri >= 0 && ri < r.input.rooms.count ? r.input.rooms[ri].id : nil
                out.append(MoistBlockLayer(surface: .floor(roomId: id), blocks: byRoom[ri] ?? []))
            }
        }

        // The wall faces.
        for L in g.walls {
            let wall = r.input.walls[L.wall]
            for side in [MoistSide.a, MoistSide.b] {
                let n = L.cols * L.rows
                var wet = Array(repeating: -1.0, count: n)
                var prov = Array(repeating: MoistProvenance.estimated, count: n)
                var tr = Array(repeating: Double.infinity, count: n)
                var any = false
                for c in 0..<L.cols {
                    for row in 0..<L.rows {
                        let i = L.cell(side, c, row)
                        guard i >= 0 else { continue }
                        let k = row * L.cols + c
                        wet[k] = r.wetness[i]; prov[k] = r.provenance[i]; tr[k] = travel[i]
                        if r.wetness[i] >= steps[0] { any = true }
                    }
                }
                guard any else { continue }
                let sm = smooth(wet, nx: L.cols, ny: L.rows)
                let mine = faceSpots.filter { $0.wall == wall.id && $0.side == side }
                var shown = Array(repeating: 0.0, count: n)
                for k in 0..<n where wet[k] > 0 {
                    if prov[k] == .scoper { shown[k] = wet[k]; continue }
                    let a = (Double(k % L.cols) + 0.5) * L.colWidth, z = (Double(k / L.cols) + 0.5) * g.h
                    let p = wall.point(along: a)
                    var dm = 9.0
                    for q in mine { dm = min(dm, ((q.along - a) * (q.along - a) + (q.z - z) * (q.z - z)).squareRoot()) }
                    for q in floorSpots { let d = simd_length(q - p); dm = min(dm, (d * d + z * z).squareRoot() + 0.3) }
                    shown[k] = max(0, sm[k]) * emphasis(travel: tr[k], toReading: dm, hasSource: hasSource)
                }
                guard shown.contains(where: { $0 >= steps[0] }) else { continue }
                let inside = wet.map { $0 >= 0 }
                let top = Double(L.rows) * g.h
                let blocks = tiles(width: min(wall.length, Double(L.cols) * L.colWidth), height: top, snap: MoistVec(0, 0)) { a, z in
                    let fx = a / L.colWidth, fy = z / g.h
                    guard let v = sample(shown, inside: inside, nx: L.cols, ny: L.rows, x: fx, y: fy) else { return nil }
                    let ci = min(L.cols - 1, max(0, Int(fx))), cj = min(L.rows - 1, max(0, Int(fy)))
                    return (v, tr[cj * L.cols + ci])
                }
                if !blocks.isEmpty { out.append(MoistBlockLayer(surface: .face(wallId: wall.id, side: side), blocks: blocks)) }
            }
        }
        return out
    }

    /// Blocks over a width x height box from `snap` (on a grid of `tile` from it); `at` gives the
    /// shown wetness and travel at a block's centre, nil outside. The block size grows when the box
    /// would hold more than `maxBlocks` wet blocks.
    static func tiles(width: Double, height: Double, snap: MoistVec, at: (Double, Double) -> (Double, Double)?) -> [MoistBlockLayer.Block] {
        guard width > 0, height > 0 else { return [] }
        var size = tile
        while true {
            let cols = Int(ceil(width / size)), rows = Int(ceil(height / size))
            var out: [MoistBlockLayer.Block] = []
            out.reserveCapacity(min(maxBlocks, cols * rows / 4))
            var over = false
            for rr in 0..<rows {
                for cc in 0..<cols {
                    let x = snap.x + (Double(cc) + 0.5) * size, y = snap.y + (Double(rr) + 0.5) * size
                    guard let q = at(x, y) else { continue }
                    let v = q.0, d = q.1
                    let k = level(v)
                    guard k >= 0 else { continue }
                    out.append(MoistBlockLayer.Block(origin: MoistVec(x - size / 2, y - size / 2), size: size, level: k, travel: d))
                    if out.count > maxBlocks { over = true; break }
                }
                if over { break }
            }
            if !over { return out }
            size *= 1.5
        }
    }
}

/// Playing the spill out from the leak, and the map's blues (the plan editor's HEAT_PALETTES.blue).
enum MoistureSpill {
    /// Metres per second the wet front moves out from the leak, and how deep the lit front is.
    static let speed = 1.1
    static let frontWidth = 0.12
    /// Long enough for any building: past this the whole map shows.
    static let seconds = 9.0

    /// How far the front has got `elapsed` seconds after the spill started (infinity once it is over).
    static func front(elapsed: Double) -> Double {
        guard elapsed >= 0 else { return 0 }
        return elapsed >= seconds ? .infinity : 0.15 + elapsed * speed
    }

    /// A wetness step's colour, 0...1 RGBA: pale blue and faint at the edge, deep and strong at the leak.
    static func rgba(_ level: Int) -> (Double, Double, Double, Double) {
        let palette: [(Double, (Double, Double, Double))] = [(0, (150, 200, 240)), (0.4, (64, 140, 214)), (1, (22, 70, 150))]
        let t = Double(min(max(level, 0), MoistBlocks.steps.count - 1) + 1) / Double(MoistBlocks.steps.count)
        let x = 0.05 + 0.95 * t
        let i = x > palette[1].0 ? 1 : 0
        let (t0, c0) = palette[i], (t1, c1) = palette[i + 1]
        let u = min(1, max(0, (x - t0) / (t1 - t0)))
        let mix = { (a: Double, b: Double) in (a + (b - a) * u) / 255 }
        return (mix(c0.0, c1.0), mix(c0.1, c1.1), mix(c0.2, c1.2), 0.92 * (0.2 + 0.8 * pow(t, 1.3)))
    }
}

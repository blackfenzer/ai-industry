import CoreGraphics

/// A placed element on the factory floor. All geometry here is in tile units (1 tile = 32 pt).
public enum Node: Hashable, Sendable {
    case pac, station(Station), splitter, specialist(Int), converger, depot
}

public struct TileRect: Equatable, Sendable {
    public var x, y, w, h: Int
    public var cg: CGRect { CGRect(x: x, y: y, width: w, height: h) }
}

/// A transport belt: H–V–H polyline from an output port to an input port, every turn 90°.
public struct Belt: Sendable {
    public let from: Node
    public let to: Node
    public let points: [CGPoint]

    public var length: CGFloat {
        zip(points, points.dropFirst()).reduce(0) { $0 + abs($1.1.x - $1.0.x) + abs($1.1.y - $1.0.y) }
    }

    /// Position and unit direction at distance `d` along the belt.
    public func point(at d: CGFloat) -> (CGPoint, CGVector) {
        var left = max(0, d)
        for (a, b) in zip(points, points.dropFirst()) {
            let len = abs(b.x - a.x) + abs(b.y - a.y)
            guard len > 0 else { continue }
            let dir = CGVector(dx: (b.x - a.x) / len, dy: (b.y - a.y) / len)
            if left <= len { return (CGPoint(x: a.x + dir.dx * left, y: a.y + dir.dy * left), dir) }
            left -= len
        }
        return (points.last ?? .zero, CGVector(dx: 1, dy: 0))
    }
}

public struct FactoryLayout: Sendable {
    public let rects: [Node: TileRect]
    public let belts: [Belt]
    /// Floor size in tiles, including a 2-tile margin.
    public let size: CGSize

    public init(specialists n: Int) {
        var rects: [Node: TileRect] = [
            .pac: TileRect(x: 2, y: 5, w: 4, h: 4),
            .converger: TileRect(x: 21, y: 8, w: 1, h: 1),
            .depot: TileRect(x: 23, y: 7, w: 3, h: 3),
        ]
        for (i, s) in Station.allCases.enumerated() { rects[.station(s)] = TileRect(x: 9, y: 1 + 5 * i, w: 4, h: 3) }
        if n > 0 { rects[.splitter] = TileRect(x: 14, y: 17, w: 1, h: 1) }
        for i in 0..<n { rects[.specialist(i)] = TileRect(x: 16, y: 16 + 4 * i, w: 4, h: 3) }

        var edges: [(Node, Node)] = Station.allCases.map { (.pac, .station($0)) }
        if n > 0 { edges.append((.pac, .splitter)) }
        edges += Station.allCases.map { (.station($0), .converger) }
        for i in 0..<n { edges += [(.splitter, .specialist(i)), (.specialist(i), .converger)] }
        edges.append((.converger, .depot))

        // Ports come from belts: each edge gets its own port, spread over the facility's tile rows.
        func portY(_ node: Node, _ i: Int, _ k: Int) -> CGFloat {
            let r = rects[node]!
            let row = k == 1 ? (r.h - 1) / 2 : Int((Double(i) * Double(r.h - 1) / Double(k - 1)).rounded())
            return CGFloat(r.y + row) + 0.5
        }
        func ordinal(_ e: Int, _ side: (Node, Node) -> Node) -> (Int, Int) {
            let node = side(edges[e].0, edges[e].1)
            let same = edges.indices.filter { side(edges[$0].0, edges[$0].1) == node }
            return (same.firstIndex(of: e)!, same.count)
        }

        belts = edges.indices.map { e in
            let (from, to) = edges[e]
            let (oi, ok) = ordinal(e) { a, _ in a }
            let (ii, ik) = ordinal(e) { _, b in b }
            let x1 = CGFloat(rects[from]!.x + rects[from]!.w), x2 = CGFloat(rects[to]!.x)
            let y1 = portY(from, oi, ok), y2 = portY(to, ii, ik)
            // Fan-out lanes: the lowest output turns first, so a source's belts never run on top of each other.
            let cx = x1 + 0.5 + CGFloat(min(ok - 1 - oi, Int(x2 - x1) - 1))
            let raw = [CGPoint(x: x1, y: y1), CGPoint(x: cx, y: y1), CGPoint(x: cx, y: y2), CGPoint(x: x2, y: y2)]
            var pts: [CGPoint] = []
            for p in raw where pts.last != p { pts.append(p) }
            return Belt(from: from, to: to, points: pts)
        }
        self.rects = rects
        size = CGSize(width: 28, height: max(15 + 4 * n, 14) + 2)
    }

    public func node(at p: CGPoint) -> Node? {
        rects.first { $0.value.cg.contains(p) }?.key
    }
}

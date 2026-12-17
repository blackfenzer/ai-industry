import AppKit
import FactoryCore
import SwiftUI

private let T: CGFloat = 32  // points per tile at 1×

struct FactoryView: View {
    let factory: Factory
    @ViewState private var selected: Facility.Kind?
    @ViewState private var zoom: CGFloat = 1
    @ViewState private var pinchStart: CGFloat?

    var body: some View {
        let layout = FactoryLayout(specialists: factory.specialists.count)
        HStack(spacing: 0) {
            ScrollView([.horizontal, .vertical]) {
                FloorCanvas(factory: factory, layout: layout, selected: selected, zoom: zoom)
                    .frame(width: layout.size.width * T * zoom, height: layout.size.height * T * zoom)
                    .contentShape(Rectangle())
                    .onTapGesture { p in
                        let node = layout.node(at: CGPoint(x: p.x / (T * zoom), y: p.y / (T * zoom)))
                        selected = node.flatMap(kind)
                    }
            }
            .background(Color.floor)
            .gesture(MagnifyGesture()
                .onChanged { v in
                    let start = pinchStart ?? zoom
                    pinchStart = start
                    zoom = min(2, max(0.5, start * v.magnification))
                }
                .onEnded { _ in pinchStart = nil })

            if let kind = selected, let facility = factory[kind] {
                InspectorView(facility: facility, hostBundle: factory.hostBundle) { selected = nil }
                    .frame(width: 320)
            }
        }
        .navigationTitle(factory.name)
        .navigationSubtitle(factory.status.rawValue)
        .toolbar {
            ToolbarItemGroup {
                Button("Zoom Out", systemImage: "minus.magnifyingglass") { zoom = max(0.5, zoom - 0.25) }
                Button("Zoom In", systemImage: "plus.magnifyingglass") { zoom = min(2, zoom + 0.25) }
            }
        }
    }

    private func kind(_ node: Node) -> Facility.Kind? {
        switch node {
        case .pac: .pac
        case .station(let s): .station(s)
        case .specialist(let i): factory.specialists.indices.contains(i) ? factory.specialists[i].kind : nil
        default: nil
        }
    }
}

// MARK: - Floor

/// `AIIndustry --snapshot out.png`: renders the simulator mid-run (clogged) to a PNG, for docs and visual checks.
@MainActor
func renderSnapshot(to path: String) -> Bool {
    let store = FactoryStore()
    for (_, event) in Simulator.script().prefix(14) { store.ingest(event) }
    guard let factory = store.factories.first else { return false }
    let layout = FactoryLayout(specialists: factory.specialists.count)
    let renderer = ImageRenderer(content: FloorCanvas(factory: factory, layout: layout, selected: nil, zoom: 1)
        .frame(width: layout.size.width * T, height: layout.size.height * T)
        .background(Color.floor))
    renderer.scale = 2
    guard let cg = renderer.cgImage,
          let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return false }
    return (try? png.write(to: URL(fileURLWithPath: path))) != nil
}

private struct FloorCanvas: View {
    let factory: Factory
    let layout: FactoryLayout
    let selected: Facility.Kind?
    let zoom: CGFloat

    private var moving: Bool {
        factory.all.contains { $0.status == .active || $0.status == .clogged || ($0.lastPacket?.timeIntervalSinceNow ?? -9) > -1.5 }
    }

    var body: some View {
        TimelineView(.animation(paused: !moving)) { timeline in
            Canvas { ctx, _ in
                ctx.scaleBy(x: zoom, y: zoom)
                let t = timeline.date.timeIntervalSinceReferenceDate
                drawGrid(&ctx)
                for belt in layout.belts { drawBelt(&ctx, belt, t, timeline.date) }
                for (node, rect) in layout.rects { drawNode(&ctx, node, scaled(rect.cg), t) }
                for belt in layout.belts { drawPorts(&ctx, belt) }
            }
        }
        .accessibilityLabel("\(factory.name) factory floor, \(factory.status.rawValue)")
    }

    private func scaled(_ r: CGRect) -> CGRect { CGRect(x: r.minX * T, y: r.minY * T, width: r.width * T, height: r.height * T) }

    private func facility(_ node: Node) -> Facility? {
        switch node {
        case .pac: factory.pac
        case .station(let s): factory.stations[s.rawValue]
        case .specialist(let i): factory.specialists.indices.contains(i) ? factory.specialists[i] : nil
        default: nil
        }
    }

    private func status(_ node: Node) -> FacilityStatus {
        if node == .splitter { return factory.specialists.contains { $0.status == .active } ? .active : .idle }
        return facility(node)?.status ?? .idle
    }

    // MARK: grid

    private func drawGrid(_ ctx: inout GraphicsContext) {
        let w = Int(layout.size.width), h = Int(layout.size.height)
        for x in 0...w {
            var p = Path()
            p.move(to: CGPoint(x: CGFloat(x) * T, y: 0))
            p.addLine(to: CGPoint(x: CGFloat(x) * T, y: CGFloat(h) * T))
            ctx.stroke(p, with: .color(x % 4 == 0 ? .gridMajor : .gridMinor), lineWidth: 1)
        }
        for y in 0...h {
            var p = Path()
            p.move(to: CGPoint(x: 0, y: CGFloat(y) * T))
            p.addLine(to: CGPoint(x: CGFloat(w) * T, y: CGFloat(y) * T))
            ctx.stroke(p, with: .color(y % 4 == 0 ? .gridMajor : .gridMinor), lineWidth: 1)
        }
        for x in stride(from: 0, through: w, by: 4) {
            for y in stride(from: 0, through: h, by: 4) {
                ctx.draw(Text("\(x),\(y)").font(.system(size: 7, design: .monospaced)).foregroundColor(.rail),
                         at: CGPoint(x: CGFloat(x) * T + 2, y: CGFloat(y) * T + 2), anchor: .topLeading)
            }
        }
    }

    // MARK: belts

    private func drawBelt(_ ctx: inout GraphicsContext, _ belt: Belt, _ t: TimeInterval, _ now: Date) {
        let into = status(belt.to)
        let state: FacilityStatus = into == .clogged ? .clogged
            : (into == .active || status(belt.from) == .active) ? .active : .idle

        var path = Path()
        path.addLines(belt.points.map { CGPoint(x: $0.x * T, y: $0.y * T) })
        ctx.stroke(path, with: .color(.rail), style: StrokeStyle(lineWidth: 12, lineJoin: .miter))
        ctx.stroke(path, with: .color(.track), style: StrokeStyle(lineWidth: 10, lineJoin: .miter))

        let color: Color = switch state {
        case .active: .belt
        case .clogged: Int(t * 2) % 2 == 0 ? .alarm : .alarm.opacity(0.3)  // 1 Hz flash, chevrons frozen
        default: .idleMark
        }
        let spacing: CGFloat = 16, length = belt.length * T
        var d = (state == .active ? CGFloat(t * 40).truncatingRemainder(dividingBy: spacing) : 0) + 4
        while d < length - 4 {
            let (p, dir) = belt.point(at: d / T)
            ctx.stroke(chevron(at: CGPoint(x: p.x * T, y: p.y * T), dir), with: .color(color), lineWidth: 1.5)
            d += spacing
        }

        // Packet tag: one per event, rides the belt for ~1 s.
        if let sent = facility(belt.to)?.lastPacket {
            let progress = now.timeIntervalSince(sent)
            if progress >= 0, progress < 1 {
                let (p, dir) = belt.point(at: belt.length * progress)
                let size = dir.dx != 0 ? CGSize(width: 12, height: 8) : CGSize(width: 8, height: 12)
                let r = CGRect(x: p.x * T - size.width / 2, y: p.y * T - size.height / 2, width: size.width, height: size.height)
                ctx.fill(Path(r), with: .color(.belt))
                ctx.stroke(Path(r), with: .color(.floor), lineWidth: 1)
            }
        }
    }

    private func chevron(at p: CGPoint, _ dir: CGVector) -> Path {
        func rot(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: p.x + x * dir.dx - y * dir.dy, y: p.y + x * dir.dy + y * dir.dx) }
        var path = Path()
        path.move(to: rot(-2, -3))
        path.addLine(to: rot(1.5, 0))
        path.addLine(to: rot(-2, 3))
        return path
    }

    private func drawPorts(_ ctx: inout GraphicsContext, _ belt: Belt) {
        let active = status(belt.to) == .active || status(belt.from) == .active
        for p in [belt.points.first!, belt.points.last!] {
            let c = CGPoint(x: p.x * T, y: p.y * T)
            let r = CGRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10)
            ctx.fill(Path(r), with: .color(.rail))
            ctx.stroke(Path(r), with: .color(.edge), lineWidth: 1)
            ctx.draw(Text("▸").font(.system(size: 8, weight: .bold)).foregroundColor(active ? .belt : .ink), at: c)
        }
    }

    // MARK: facilities

    private func drawNode(_ ctx: inout GraphicsContext, _ node: Node, _ rect: CGRect, _ t: TimeInterval) {
        switch node {
        case .splitter, .converger:
            let r = rect.insetBy(dx: 3, dy: 3)
            ctx.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(.panel))
            ctx.stroke(Path(roundedRect: r, cornerRadius: 2), with: .color(.edge), lineWidth: 1.5)
            var img = ctx.resolve(Image(systemName: node == .splitter ? "arrow.triangle.branch" : "arrow.triangle.merge"))
            img.shading = .color(status(node) == .active ? .belt : .inkDim)
            ctx.draw(img, at: CGPoint(x: r.midX, y: r.midY))
        case .depot:
            let stored = factory.all.filter { $0.result != nil }.count
            frame(&ctx, rect, accent: .done, code: "STASH-01", selected: false, t: t, blink: false)
            icon(&ctx, "shippingbox", rect, .done)
            title(&ctx, "STASH", rect)
            ctx.draw(Text("\(stored) results").font(.system(size: 9, design: .monospaced)).foregroundColor(.inkDim),
                     at: CGPoint(x: rect.minX + 8, y: rect.minY + 56), anchor: .leading)
        default:
            guard let f = facility(node) else { return }
            let isPAC = node == .pac
            frame(&ctx, rect, accent: f.status.color, code: "\(f.code) // \(isPAC ? "CORE" : f.title)",
                  selected: selected == f.kind, t: t, blink: f.status == .active)
            icon(&ctx, symbol(node), rect, f.status == .idle ? .inkDim : f.status.color)
            title(&ctx, isPAC ? factory.name.uppercased() : f.title, rect)
            let detail = isPAC ? "\(factory.sessions.count) sess · \(factory.specialists.count) agents" : (f.action.isEmpty ? "standby" : f.action)
            ctx.draw(Text(truncate(detail, Int(rect.width / 6.2) - 2)).font(.system(size: 10, design: .monospaced)).foregroundColor(.inkDim),
                     at: CGPoint(x: rect.minX + 8, y: rect.minY + 56), anchor: .leading)
            if isPAC {
                ctx.draw(Text(truncate(f.logs.last.map { String($0.split(separator: " ", maxSplits: 1).last ?? "") } ?? "online", 18))
                    .font(.system(size: 9, design: .monospaced)).foregroundColor(.inkDim.opacity(0.7)),
                         at: CGPoint(x: rect.minX + 8, y: rect.minY + 76), anchor: .leading)
            }
            statusBar(&ctx, f.status, rect, t)
        }
    }

    private func symbol(_ node: Node) -> String {
        switch node {
        case .pac: "cpu"
        case .station(.scanner): "doc.text.magnifyingglass"
        case .station(.fabricator): "hammer"
        case .station(.testRig): "terminal"
        default: "person.crop.square"
        }
    }

    private func frame(_ ctx: inout GraphicsContext, _ rect: CGRect, accent: Color, code: String, selected: Bool,
                       t: TimeInterval, blink: Bool) {
        let r = rect.insetBy(dx: 2, dy: 2)
        let shape = Path(roundedRect: r, cornerRadius: 2)
        ctx.fill(shape, with: .color(.panel))
        ctx.stroke(shape, with: .color(selected ? .ink : .edge), lineWidth: selected ? 2 : 1.5)
        ctx.fill(Path(CGRect(x: r.minX, y: r.minY, width: r.width, height: 4)), with: .color(accent))
        ctx.draw(Text(truncate(code, Int((r.width - 22) / 4.85), tail: true)).font(.system(size: 8, weight: .medium, design: .monospaced)).foregroundColor(.inkDim),
                 at: CGPoint(x: r.minX + 6, y: r.minY + 13), anchor: .leading)
        let ledOn = !blink || Int(t * 3) % 2 == 0
        ctx.fill(Path(ellipseIn: CGRect(x: r.maxX - 11, y: r.minY + 10, width: 6, height: 6)),
                 with: .color(ledOn ? accent : accent.opacity(0.3)))
        var line = Path()
        line.move(to: CGPoint(x: r.minX, y: r.minY + 22))
        line.addLine(to: CGPoint(x: r.maxX, y: r.minY + 22))
        ctx.stroke(line, with: .color(.edge), lineWidth: 1)
    }

    private func icon(_ ctx: inout GraphicsContext, _ name: String, _ rect: CGRect, _ color: Color) {
        var img = ctx.resolve(Image(systemName: name))
        img.shading = .color(color)
        ctx.draw(img, at: CGPoint(x: rect.minX + 15, y: rect.minY + 36))
    }

    private func title(_ ctx: inout GraphicsContext, _ text: String, _ rect: CGRect) {
        ctx.draw(Text(truncate(text, Int((rect.width - 36) / 6.7), tail: true)).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundColor(.ink),
                 at: CGPoint(x: rect.minX + 28, y: rect.minY + 36), anchor: .leading)
    }

    private func statusBar(_ ctx: inout GraphicsContext, _ status: FacilityStatus, _ rect: CGRect, _ t: TimeInterval) {
        let r = CGRect(x: rect.minX + 2, y: rect.maxY - 18, width: rect.width - 4, height: 16)
        ctx.fill(Path(r), with: .color(.track))
        switch status {
        case .clogged:
            var hazard = ctx
            hazard.clip(to: Path(r))
            hazard.fill(Path(r), with: .color(.alarm))
            var x = r.minX - r.height
            while x < r.maxX {
                var stripe = Path()
                stripe.move(to: CGPoint(x: x, y: r.maxY))
                stripe.addLine(to: CGPoint(x: x + r.height, y: r.minY))
                stripe.addLine(to: CGPoint(x: x + r.height + 6, y: r.minY))
                stripe.addLine(to: CGPoint(x: x + 6, y: r.maxY))
                hazard.fill(stripe, with: .color(.belt))
                x += 12
            }
            let label = CGRect(x: r.midX - 32, y: r.minY + 2, width: 64, height: r.height - 4)
            hazard.fill(Path(label), with: .color(.floor))
            hazard.draw(Text("⚠ CLOGGED").font(.system(size: 8, weight: .heavy, design: .monospaced)).foregroundColor(.alarm),
                        at: CGPoint(x: label.midX, y: label.midY))
        case .active:
            var bar = ctx
            bar.clip(to: Path(r))
            let phase = CGFloat((t * 0.8).truncatingRemainder(dividingBy: 1))
            bar.fill(Path(CGRect(x: r.minX - 40 + phase * (r.width + 40), y: r.minY + 4, width: 40, height: r.height - 8)),
                     with: .color(.belt))
        case .complete:
            ctx.fill(Path(CGRect(x: r.minX, y: r.minY + 6, width: r.width, height: 4)), with: .color(.done))
        case .idle:
            ctx.draw(Text("IDLE").font(.system(size: 8, design: .monospaced)).foregroundColor(.idleMark),
                     at: CGPoint(x: r.midX, y: r.midY))
        }
    }

    private func truncate(_ s: String, _ n: Int, tail: Bool = false) -> String {
        guard s.count > n, n > 3 else { return s }
        if tail { return String(s.prefix(n - 1)) + "…" }
        let keep = n - 1
        return String(s.prefix(keep / 2)) + "…" + String(s.suffix(keep - keep / 2))
    }
}

// MARK: - Inspector

private struct InspectorView: View {
    let facility: Facility
    let hostBundle: String?
    let close: () -> Void
    @ViewState private var tab = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(facility.code) // \(facility.title)").font(.caption.monospaced()).foregroundStyle(Color.inkDim)
                    Text(facility.status.label).font(.headline.monospaced()).foregroundStyle(facility.status.color)
                }
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Close inspector")
                    .accessibilityLabel("Close inspector")
            }
            .padding(12)

            Picker("Tab", selection: $tab) {
                Text("Live Log").tag(0)
                Text("I/O").tag(1)
                Text("Result").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)

            Divider().padding(.top, 8)

            Group {
                switch tab {
                case 0:
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 3) {
                                ForEach(Array(facility.logs.enumerated()), id: \.offset) { i, line in
                                    Text(line).id(i).textSelection(.enabled)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                        }
                        .onChange(of: facility.logs.count, initial: true) {
                            proxy.scrollTo(facility.logs.count - 1, anchor: .bottom)
                        }
                    }
                case 1: pane(facility.input)
                default: pane(facility.result)
                }
            }
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(Color.inkDim)
            .frame(maxHeight: .infinity)

            Divider()
            Button { Update.runningApp(hostBundle)?.activate() } label: {
                Label("Jump to App", systemImage: "arrow.up.forward.app")
            }
            .disabled(Update.runningApp(hostBundle) == nil)
            .help(hostBundle.map { "Bring \($0) to the front" } ?? "Host app unknown for this session")
            .padding(12)
        }
        .background(Color.panel)
    }

    private func pane(_ text: String?) -> some View {
        ScrollView {
            Text(text ?? "—")
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
    }
}

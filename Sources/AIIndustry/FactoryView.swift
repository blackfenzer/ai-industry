import AppKit
import FactoryCore
import QuartzCore
import SwiftUI

private let T: CGFloat = 32  // points per tile at 1×

struct FactoryView: View {
    let factory: Factory
    @ViewState private var selected: Facility.Kind?
    @ViewState private var zoom: CGFloat = 1
    @ViewState private var pinchStart: CGFloat?
    @ViewState private var showFPS = true
    @ViewState private var meter = FrameMeter()

    var body: some View {
        let layout = FactoryLayout(specialists: factory.specialists.count)
        HStack(spacing: 0) {
            ScrollView([.horizontal, .vertical]) {
                FloorCanvas(factory: factory, layout: layout, selected: selected, zoom: zoom, meter: meter)
                    .frame(width: layout.size.width * T * zoom, height: layout.size.height * T * zoom)
                    .contentShape(Rectangle())
                    .onTapGesture { p in
                        let node = layout.node(at: CGPoint(x: p.x / (T * zoom), y: p.y / (T * zoom)))
                        selected = node.flatMap(kind)
                    }
            }
            .background(Color.floor)
            .overlay(alignment: .topTrailing) {
                if showFPS { FPSBadge(meter: meter).padding(8) }
            }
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
                Toggle(isOn: $showFPS) { Label("FPS", systemImage: "speedometer") }
                    .help("Show frame rate and draw time")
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
    let renderer = ImageRenderer(content: FloorCanvas(factory: factory, layout: layout, selected: nil, zoom: 1, meter: nil)
        .frame(width: layout.size.width * T, height: layout.size.height * T)
        .background(Color.floor))
    renderer.scale = 2
    guard let cg = renderer.cgImage,
          let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return false }
    return (try? png.write(to: URL(fileURLWithPath: path))) != nil
}

/// `AIIndustry --bench`: times the motion layer's draw closure (the same number the FPS badge shows)
/// over 240 offscreen renders of the clogged mid-run floor with 2 subagents.
@MainActor
func benchmark() -> String {
    let store = FactoryStore()
    for (_, event) in Simulator.script().prefix(14) { store.ingest(event) }
    guard let factory = store.factories.first else { return "no factory" }
    let layout = FactoryLayout(specialists: factory.specialists.count)
    let meter = FrameMeter()
    var samples: [Double] = []
    for i in 0..<260 {
        // A fresh renderer each time forces a real draw (a reused one returns its cached image).
        let renderer = ImageRenderer(content: FloorCanvas(factory: factory, layout: layout, selected: nil, zoom: 1, meter: meter)
            .frame(width: layout.size.width * T, height: layout.size.height * T))
        _ = renderer.cgImage
        if i >= 20 { samples.append(meter.lastMs) }  // skip warm-up
    }
    samples.sort()
    let median = samples[samples.count / 2], p95 = samples[samples.count * 95 / 100]
    let hz = NSScreen.main?.maximumFramesPerSecond ?? 60
    // CPU time to build one frame's draw list; GPU rasterization comes after and isn't in this number.
    return String(format: "motion layer CPU per frame: median %.3f ms, p95 %.3f ms (budget at %d Hz: %.2f ms, %.1f%% used)",
                  median, p95, hz, 1000 / Double(hz), p95 / (1000 / Double(hz)) * 100)
}

/// Counts real Canvas draws (not timeline ticks) in the last second, and how long each draw closure takes.
/// Only touched on the main thread, where Canvas draws.
final class FrameMeter: @unchecked Sendable {
    private var stamps: [CFTimeInterval] = []
    private(set) var lastMs = 0.0
    private(set) var avgMs = 0.0

    func record(since start: CFTimeInterval) {
        let end = CACurrentMediaTime()
        lastMs = (end - start) * 1000
        avgMs = avgMs == 0 ? lastMs : avgMs * 0.9 + lastMs * 0.1
        stamps.append(end)
        while let first = stamps.first, end - first > 1 { stamps.removeFirst() }
    }

    /// Frames drawn in the last second; 0 once drawing has stopped (timeline paused).
    var fps: Int {
        guard let last = stamps.last, CACurrentMediaTime() - last < 0.25 else { return 0 }
        return stamps.count
    }
}

private struct FPSBadge: View {
    let meter: FrameMeter
    private let hz = NSScreen.main?.maximumFramesPerSecond ?? 60

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let fps = meter.fps
            Text(fps == 0 ? "PAUSED · idle · \(hz) Hz display"
                 : String(format: "%d FPS / %d Hz · cpu %.2f ms", fps, hz, meter.avgMs))
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(fps == 0 ? Color.inkDim : fps >= hz * 9 / 10 ? Color.done : Color.belt)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Color.panel.opacity(0.92))
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.edge, lineWidth: 1))
        }
        .accessibilityLabel("Frame rate")
    }
}

/// The grid never animates: it lives outside the TimelineView, is Equatable so store changes skip it,
/// and is flattened once with drawingGroup instead of being redrawn every frame.
private struct GridLayer: View, Equatable {
    let size: CGSize
    let zoom: CGFloat

    var body: some View {
        Canvas { ctx, _ in
            ctx.scaleBy(x: zoom, y: zoom)
            let w = Int(size.width), h = Int(size.height)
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
        .drawingGroup()
    }
}

private struct FloorCanvas: View {
    let factory: Factory
    let layout: FactoryLayout
    let selected: Facility.Kind?
    let zoom: CGFloat
    let meter: FrameMeter?

    private var moving: Bool {
        factory.all.contains { $0.status == .active || $0.status == .clogged || ($0.lastPacket?.timeIntervalSinceNow ?? -9) > -1.5 }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            GridLayer(size: layout.size, zoom: zoom).equatable()
            // Static layer: tracks, facilities, text and icons. Redrawn only when the store changes.
            Canvas { ctx, _ in
                ctx.scaleBy(x: zoom, y: zoom)
                for belt in layout.belts { drawTrack(&ctx, belt) }
                for (node, rect) in layout.rects { drawNode(&ctx, node, scaled(rect.cg)) }
                for belt in layout.belts { drawPorts(&ctx, belt) }
            }
            // Motion layer at display rate: only chevrons, packets, LEDs and progress bars, all from timeline.date.
            TimelineView(.animation(paused: !moving)) { timeline in
                Canvas { ctx, _ in
                    let start = CACurrentMediaTime()
                    ctx.scaleBy(x: zoom, y: zoom)
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    for belt in layout.belts { drawFlow(&ctx, belt, t, timeline.date) }
                    for (node, rect) in layout.rects { drawMotion(&ctx, node, scaled(rect.cg), t) }
                    meter?.record(since: start)
                }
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

    // MARK: belts

    private func drawTrack(_ ctx: inout GraphicsContext, _ belt: Belt) {
        var path = Path()
        path.addLines(belt.points.map { CGPoint(x: $0.x * T, y: $0.y * T) })
        ctx.stroke(path, with: .color(.rail), style: StrokeStyle(lineWidth: 12, lineJoin: .miter))
        ctx.stroke(path, with: .color(.track), style: StrokeStyle(lineWidth: 10, lineJoin: .miter))
    }

    private func drawFlow(_ ctx: inout GraphicsContext, _ belt: Belt, _ t: TimeInterval, _ now: Date) {
        let into = status(belt.to)
        let state: FacilityStatus = into == .clogged ? .clogged
            : (into == .active || status(belt.from) == .active) ? .active : .idle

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

    /// Blinking LED and sweeping progress bar for working facilities; the rest of a facility is static.
    private func drawMotion(_ ctx: inout GraphicsContext, _ node: Node, _ rect: CGRect, _ t: TimeInterval) {
        guard let f = facility(node), f.status == .active else { return }
        let r = rect.insetBy(dx: 2, dy: 2)
        if Int(t * 3) % 2 == 0 {
            ctx.fill(Path(ellipseIn: CGRect(x: r.maxX - 11, y: r.minY + 10, width: 6, height: 6)), with: .color(.belt))
        }
        let bar = CGRect(x: rect.minX + 2, y: rect.maxY - 18, width: rect.width - 4, height: 16)
        var clipped = ctx
        clipped.clip(to: Path(bar))
        let phase = CGFloat((t * 0.8).truncatingRemainder(dividingBy: 1))
        clipped.fill(Path(CGRect(x: bar.minX - 40 + phase * (bar.width + 40), y: bar.minY + 4, width: 40, height: bar.height - 8)),
                     with: .color(.belt))
    }

    private func drawNode(_ ctx: inout GraphicsContext, _ node: Node, _ rect: CGRect) {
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
            frame(&ctx, rect, accent: .done, code: "STASH-01", selected: false, blink: false)
            icon(&ctx, "shippingbox", rect, .done)
            title(&ctx, "STASH", rect)
            ctx.draw(Text("\(stored) results").font(.system(size: 9, design: .monospaced)).foregroundColor(.inkDim),
                     at: CGPoint(x: rect.minX + 8, y: rect.minY + 56), anchor: .leading)
        default:
            guard let f = facility(node) else { return }
            let isPAC = node == .pac
            frame(&ctx, rect, accent: f.status.color, code: "\(f.code) // \(isPAC ? "CORE" : f.title)",
                  selected: selected == f.kind, blink: f.status == .active)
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
            statusBar(&ctx, f.status, rect)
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
                       blink: Bool) {
        let r = rect.insetBy(dx: 2, dy: 2)
        let shape = Path(roundedRect: r, cornerRadius: 2)
        ctx.fill(shape, with: .color(.panel))
        ctx.stroke(shape, with: .color(selected ? .ink : .edge), lineWidth: selected ? 2 : 1.5)
        ctx.fill(Path(CGRect(x: r.minX, y: r.minY, width: r.width, height: 4)), with: .color(accent))
        ctx.draw(Text(truncate(code, Int((r.width - 22) / 4.85), tail: true)).font(.system(size: 8, weight: .medium, design: .monospaced)).foregroundColor(.inkDim),
                 at: CGPoint(x: r.minX + 6, y: r.minY + 13), anchor: .leading)
        // A blinking LED is drawn dim here; the motion layer lights it on the beat.
        ctx.fill(Path(ellipseIn: CGRect(x: r.maxX - 11, y: r.minY + 10, width: 6, height: 6)),
                 with: .color(blink ? accent.opacity(0.3) : accent))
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

    private func statusBar(_ ctx: inout GraphicsContext, _ status: FacilityStatus, _ rect: CGRect) {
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
            break  // the sweep is drawn by the motion layer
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

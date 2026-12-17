import FactoryCore
import SwiftUI

struct OverviewView: View {
    let model: AppModel
    @ViewState private var selection: String?

    var body: some View {
        let factories = model.store.factories
        NavigationSplitView {
            List(factories, selection: $selection) { factory in
                FactoryRow(factory: factory).tag(factory.id)
            }
            .overlay {
                if factories.isEmpty {
                    ContentUnavailableView("No factories yet", systemImage: "building.2",
                                           description: Text("Add the hooks from the README, or run the Simulator."))
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let error = model.serverError {
                    Text(error).font(.caption).foregroundStyle(Color.alarm).padding(8)
                }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            if let factory = factories.first(where: { $0.id == selection }) {
                FactoryView(factory: factory)
            } else {
                ContentUnavailableView("Select a factory", systemImage: "square.grid.3x3")
            }
        }
        .toolbar {
            Button { model.toggleSimulator() } label: {
                Label(model.simulating ? "Stop Simulator" : "Simulator",
                      systemImage: model.simulating ? "stop.fill" : "play.fill")
            }
            .help("Replay a scripted session through the same path real hooks use")
        }
        .onChange(of: factories.count) {
            if selection == nil || !factories.contains(where: { $0.id == selection }) { selection = factories.last?.id }
        }
    }
}

private struct FactoryRow: View {
    let factory: Factory

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(factory.name).font(.headline)
                Text("\(factory.activeCount) active").font(.caption).foregroundStyle(Color.inkDim)
            }
            Spacer()
            Text(factory.status.rawValue)
                .font(.caption2.monospaced().bold())
                .foregroundStyle(factory.status.color)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(factory.status.color.opacity(0.15))
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(factory.status.color, lineWidth: 1))
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

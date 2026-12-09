import SwiftUI
import AppKit
import OrganizerCore

struct ReviewView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 14) {
                ForEach(model.queue) { item in
                    ReviewCard(item: item).id(item.id)
                }
            }
            .padding(20)
        }
        .navigationTitle("Review")
        .overlay {
            if model.queue.isEmpty {
                ContentUnavailableView("Nothing to review", systemImage: "checkmark.seal",
                                       description: Text("Clean matches (both scores above \(model.config.autoOrganizeThreshold)%) are organized automatically."))
            }
        }
    }
}

struct ConfidenceBar: View {
    var label: String
    var value: Int
    var threshold: Int

    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.caption).foregroundStyle(.secondary).frame(width: 62, alignment: .leading)
            ProgressView(value: Double(value), total: 100)
                .tint(value > threshold ? .green : (value >= 60 ? .orange : .red))
                .frame(width: 120)
            Text("\(value)%").font(.caption.monospacedDigit())
        }
    }
}

struct ReviewCard: View {
    @EnvironmentObject var model: AppModel
    let item: QueueItem
    @State private var name = ""
    @State private var destination = ""
    @State private var guessIndex = 0
    @State private var confirmDismiss = false

    var guess: Guess? { item.guesses.indices.contains(guessIndex) ? item.guesses[guessIndex] : nil }

    var allowedDestinations: [Destination] {
        // Grouped episodes must go to a TV library.
        item.paths.isEmpty ? model.config.destinations : model.config.tvDestinations
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: item.reviewType == .tv ? "tv" : "film")
                Text(item.name).font(.headline).textSelection(.enabled)
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)).foregroundStyle(.secondary)
                if item.episodeCount > 0 { Text("\(item.episodeCount) episode(s)").foregroundStyle(.secondary) }
            }
            Text(item.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2)

            if let blocked = item.blockedReason {
                Label(blocked, systemImage: "hand.raised").font(.callout).foregroundStyle(.orange)
            }

            if let guess {
                VStack(alignment: .leading, spacing: 4) {
                    if item.guesses.count > 1 {
                        Picker("Suggestion", selection: $guessIndex) {
                            ForEach(item.guesses.indices, id: \.self) { i in Text(item.guesses[i].name).tag(i) }
                        }
                        .pickerStyle(.segmented).labelsHidden()
                    }
                    ConfidenceBar(label: "Title", value: guess.titleConfidence, threshold: model.config.autoOrganizeThreshold)
                    ConfidenceBar(label: "Category", value: guess.destinationConfidence, threshold: model.config.autoOrganizeThreshold)
                    Text(guess.reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if guess.aliases.count > 1 { Text("Also seen as: \(guess.aliases.joined(separator: " · "))").font(.caption).foregroundStyle(.secondary) }
                }
            } else {
                Text("No suggestion could be made from the names.").foregroundStyle(.secondary)
            }

            HStack {
                TextField("Organized name, e.g. Movie Name (2008)", text: $name).textFieldStyle(.roundedBorder)
                Picker("Library", selection: $destination) {
                    ForEach(allowedDestinations) { Text($0.name).tag($0.id) }
                }
                .frame(width: 200).labelsHidden()
                Button("Organize") { model.resolve(item, name: name, destination: destination) }
                    .buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || destination.isEmpty || model.busy != nil)
                Menu {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(item.sourceURLs) }
                    Button("Dismiss (leave files, stop asking)…") { confirmDismiss = true }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).frame(width: 30)
            }
        }
        .padding(16)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
        .onAppear(perform: applyGuess)
        .onChange(of: guessIndex) { applyGuess() }
        .confirmationDialog("Dismiss \(item.name)?", isPresented: $confirmDismiss) {
            Button("Dismiss", role: .destructive) { model.dismiss(item) }
        } message: { Text("Its files stay where they are and it will not be suggested again.") }
    }

    func applyGuess() {
        name = guess?.name ?? item.name
        let d = guess?.destination ?? ""
        destination = allowedDestinations.contains { $0.id == d } ? d : (allowedDestinations.first?.id ?? "")
    }
}

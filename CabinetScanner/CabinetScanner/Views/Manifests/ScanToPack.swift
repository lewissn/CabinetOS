import CabinetDesign
import SwiftUI

// MARK: - Scan to pack
//
// From Packing, one scan of a job label goes straight to packing it, in the
// same order the job page offers it:
//
//   1. a manual consignment already open: its boxes
//   2. a job that can be packed panel by panel (its ERP export has panel
//      labels; BJS and the like, not APC): its own packing, started or
//      carried on, and its boxes. No manifest needed first: the office ticks
//      the job onto one later and the boxes move with it.
//   3. otherwise the raise sheet, already filled in, and raising it carries
//      on into packing.
//
// Everything here reuses the job page's own pieces: the label parser, the
// job index lookup, JobConsignmentViewModel and its raise sheet.

struct PackJobScreen: View {
    let target: JobLabelTarget

    private enum LoadState {
        case finding
        case found(id: String, title: String, reference: String?)
        case choices([JobSearchResult])
        case failed(String)
    }

    @State private var state: LoadState = .finding
    private let service = JobIndexService()

    var body: some View {
        Group {
            switch state {
            case .found(let id, let title, let reference):
                JobConsignmentScope(jobId: id) {
                    PackJobContent(title: title, reference: reference)
                }
                .id(id)
            case .finding:
                frame { LoadingLine("Finding the job").section(top: PaperSpace.xxl) }
            case .choices(let results):
                frame {
                    if results.isEmpty {
                        PaperEmptyState("Not in the job index",
                                        message: "\(label) hasn't been imported or seen by a webhook yet, so it can't be packed from here.")
                            .section(top: PaperSpace.xxl)
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            PaperSectionHeader("More than one job has this number")
                            ForEach(results) { result in
                                Button {
                                    state = .found(id: result.id, title: result.displayTitle, reference: result.salesOrderNumber.map { "SO \($0)" })
                                } label: {
                                    JobSearchResultRow(result: result)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .section(top: PaperSpace.xxl)
                    }
                }
            case .failed(let message):
                frame {
                    PaperEmptyState("The job didn't load", message: message, actionTitle: "Try again") {
                        Task { await find() }
                    }
                    .section(top: PaperSpace.xxl)
                }
            }
        }
        .task { await find() }
    }

    private var label: String {
        switch target {
        case .salesOrder(let number): "SO \(number)"
        case .jobId: "This job"
        }
    }

    private func frame<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let body = content()
        return PushedScreen(back: "Packing") {
            VStack(alignment: .leading, spacing: 0) {
                Code(label, color: PaperColor.ink, size: 14).padding(.top, PaperSpace.s)
                body
            }
            .screen()
        }
    }

    private func find() async {
        if case .found = state { return }
        state = .finding
        switch target {
        case .jobId(let id):
            state = .found(id: id, title: "This job", reference: nil)
        case .salesOrder(let number):
            do {
                let response = try await service.search(query: number)
                let exact = response.results.filter { $0.salesOrderNumber == number }
                if exact.count == 1, let only = exact.first {
                    state = .found(id: only.id, title: only.displayTitle, reference: "SO \(number)")
                } else {
                    state = .choices(exact)
                }
            } catch {
                state = .failed((error as? JobIndexError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }
}

/// The job, found: its open consignment's boxes, or the way to raise one.
private struct PackJobContent: View {
    let title: String
    let reference: String?

    @EnvironmentObject private var viewModel: JobConsignmentViewModel
    @State private var showingRaise = false
    @State private var offeredRaise = false
    /// The job's own packing, once started: this screen becomes its boxes.
    @State private var panelPacking: PanelPacking?
    @State private var triedPanels = false

    var body: some View {
        if let open = viewModel.openConsignment {
            ManualManifestScreen(manifest: open.manualManifest(jobId: viewModel.jobId), backLabel: "Packing")
                .id(open.id)
        } else if let target = panelPacking {
            BoxListView(
                consignment: target.consignment,
                manifestId: target.manifestId,
                manifestName: target.manifestName,
                courier: target.courier,
                back: "Packing"
            )
            .id(target.id)
        } else {
            PushedScreen(back: "Packing") {
                VStack(alignment: .leading, spacing: PaperSpace.s) {
                    if let reference { Code(reference, color: PaperColor.ink, size: 14) }
                    Text(title)
                        .paperType(.largeTitle)
                        .foregroundStyle(PaperColor.ink)
                        .fixedSize(horizontal: false, vertical: true)

                    if viewModel.info == nil, let error = viewModel.errorMessage {
                        Notice(text: error, tone: .held).section(top: PaperSpace.xxl)
                    } else if !viewModel.hasLoaded {
                        LoadingLine("Checking how this job is packed").section(top: PaperSpace.xxl)
                    } else if viewModel.isStartingPacking {
                        LoadingLine("Opening its packing").section(top: PaperSpace.xxl)
                    } else if viewModel.canPackPanels {
                        // Starting the panel packing failed: say why, and
                        // leave both ways on from here to the person.
                        if let error = viewModel.packingError {
                            Notice(text: error, tone: .held).section(top: PaperSpace.xxl)
                        }
                        Button {
                            startPanelPacking()
                        } label: {
                            Label { Text("Start packing") } icon: {
                                PaperIcon(.box, size: 18, color: PaperColor.onAccent)
                            }
                        }
                        .buttonStyle(.paperPill(.accent, .floor, fullWidth: true))
                        .padding(.top, PaperSpace.l)
                        Button("Raise a manual consignment instead") { showingRaise = true }
                            .buttonStyle(.paperText(PaperColor.secondary, .footnote, weight: .semibold))
                            .padding(.top, PaperSpace.xs)
                    } else if viewModel.info != nil {
                        Text("No courier consignment is open for this job.")
                            .paperType(.subhead)
                            .foregroundStyle(PaperColor.secondary)
                            .section(top: PaperSpace.xxl)
                        Button {
                            showingRaise = true
                        } label: {
                            Label { Text("Raise courier consignment") } icon: { PaperIcon(.truck, size: 18) }
                        }
                        .buttonStyle(.paperPill(.accent, .floor, fullWidth: true))
                        .padding(.top, PaperSpace.l)
                    }
                }
                .screen()
            }
            .sheet(isPresented: $showingRaise) {
                // Raising sets the open consignment, and this screen becomes
                // its boxes.
                RaiseConsignmentSheet { _ in showingRaise = false }
                    .environmentObject(viewModel)
                    .paperSheet(detents: [.medium, .large])
            }
            // The reason for scanning was to pack it: once both reads are in
            // and nothing's open, go straight into its panel packing, or
            // offer the raise sheet once when it can't be packed that way.
            .onChange(of: viewModel.hasLoaded, initial: true) { _, loaded in
                guard loaded, viewModel.openConsignment == nil else { return }
                if viewModel.canPackPanels {
                    guard !triedPanels else { return }
                    triedPanels = true
                    startPanelPacking()
                } else if !offeredRaise, viewModel.info != nil {
                    offeredRaise = true
                    showingRaise = true
                }
            }
        }
    }

    private func startPanelPacking() {
        Task {
            if let target = await viewModel.startPacking() { panelPacking = target }
        }
    }
}

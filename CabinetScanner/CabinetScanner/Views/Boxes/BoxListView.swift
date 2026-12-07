import CabinetDesign
import SwiftUI

/// A consignment's boxes: what's in boxes so far, the boxes themselves,
/// chips to add one by type, and Finish consignment as the floor button.
struct BoxListView: View {
    @StateObject private var viewModel: BoxListViewModel
    @EnvironmentObject var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var boxToDelete: Box?
    /// The box being looked at: tapped in the list, or just started from the
    /// "next box" prompt and opened straight away.
    ///
    /// Held here rather than pushed onto the stack's path by a value link:
    /// from a job's page this screen is itself opened off the path, and a
    /// value pushed above it made the stack drop this screen, so the tap
    /// bounced back and Back skipped past the job.
    @State private var openedBox: Box?
    @State private var isStartingBox = false
    /// Finished: offer photos of the packed consignment before leaving.
    @State private var showingPackedPhotos = false
    @EnvironmentObject private var toaster: Toaster
    @AppStorage("labels.printOnClose") private var printOnClose = true
    private let back: String

    init(consignment: Consignment, manifestId: String, manifestName: String, courier: String? = nil, back: String = "Consignments") {
        self.back = back
        _viewModel = StateObject(wrappedValue: BoxListViewModel(
            consignment: consignment,
            manifestId: manifestId,
            manifestName: manifestName,
            courier: courier
        ))
    }

    private var consignment: Consignment { viewModel.consignment }

    /// Panels in this consignment's boxes, from the boxes just fetched.
    private var panelsInBoxes: Int {
        viewModel.boxes.filter { $0.boxType == .panel }.reduce(0) { $0 + $1.itemCount }
    }

    var body: some View {
        PushedScreen(back: back, scrolls: false) {
            List {
                header.paperListRow()

                if !viewModel.hasLoaded && viewModel.boxes.isEmpty {
                    LoadingLine("Loading boxes").paperListRow(top: PaperSpace.xxl)
                } else {
                    summary.paperListRow(top: PaperSpace.xxl)

                    if let error = viewModel.errorMessage {
                        Notice(text: error, tone: .held).paperListRow(top: PaperSpace.xxl)
                    }

                    nextStep.paperListRow(top: PaperSpace.xxl)

                    if !viewModel.openBoxes.isEmpty {
                        PaperSectionHeader("Open boxes").paperListRow(top: PaperSpace.section)
                        ForEach(viewModel.openBoxes) { box in
                            ListButtonRow { openedBox = box } content: { BoxRow(box: box) }
                                .paperListRow()
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        boxToDelete = box
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                        }
                    }

                    if !viewModel.closedBoxes.isEmpty {
                        PaperSectionHeader("Closed boxes").paperListRow(top: PaperSpace.section)
                        ForEach(viewModel.closedBoxes) { box in
                            ListButtonRow { openedBox = box } content: { BoxRow(box: box) }
                                .paperListRow()
                        }
                    }

                    if viewModel.boxes.isEmpty && !failedEmpty {
                        PaperEmptyState("No boxes yet", message: "Add a box below to start packing this consignment.")
                            .paperListRow(top: PaperSpace.l)
                    }

                    addChips.paperListRow(top: PaperSpace.xl)

                    if !viewModel.boxes.isEmpty {
                        Button {
                            printLabels(viewModel.boxes, numbered: true)
                        } label: {
                            Label { Text("Print all \(viewModel.boxes.count) labels") } icon: { PaperIcon(.printer, size: 18) }
                        }
                        .buttonStyle(.paperPill(.outline, .large, fullWidth: true))
                        .paperListRow(top: PaperSpace.section)
                    }

                    Button {
                        Task { await viewModel.finishConsignment() }
                    } label: {
                        if viewModel.isFinishing {
                            ProgressView().tint(PaperColor.onAccent)
                        } else {
                            Text("Finish consignment")
                        }
                    }
                    .buttonStyle(.paperPill(.accent, .floor, fullWidth: true))
                    .disabled(viewModel.isFinishing)
                    .paperListRow(top: PaperSpace.section, bottom: 120)
                }
            }
            .paperList()
            .refreshable {
                await viewModel.loadBoxes()
            }
        }
        .navigationDestination(item: $openedBox) { box in
            BoxDetailView(
                box: box,
                manifestId: viewModel.manifestId,
                consignmentId: viewModel.consignment.id,
                customerName: viewModel.consignment.customerName,
                manifestName: viewModel.manifestName,
                courier: viewModel.courier
            )
        }
        .alert(
            boxToDelete.map { "Delete \($0.title.lowercased())?" } ?? "Delete box?",
            isPresented: .init(
                get: { boxToDelete != nil },
                set: { if !$0 { boxToDelete = nil } }
            )
        ) {
            Button("Keep box", role: .cancel) { boxToDelete = nil }
            Button("Delete box", role: .destructive) {
                if let box = boxToDelete {
                    Task { await viewModel.deleteBox(box) }
                }
                boxToDelete = nil
            }
        } message: {
            Text("The box and everything scanned into it are deleted. This can't be undone.")
        }
        .sheet(isPresented: $viewModel.showFinishSheet) {
            MissingItemsSheet(
                missingItems: viewModel.missingItems,
                onDismiss: { viewModel.showFinishSheet = false }
            )
            .paperSheet(detents: [.medium, .large])
        }
        .overlay(alignment: .bottom) {
            ToastView(message: $viewModel.toastMessage)
        }
        .task {
            await viewModel.loadBoxes()
        }
        .onChange(of: viewModel.isComplete) { _, complete in
            if complete { showingPackedPhotos = true }
        }
        // Photos of the packed consignment, as the ShopVOX app used to take;
        // leaving the sheet leaves the consignment, as finishing did before.
        .sheet(isPresented: $showingPackedPhotos, onDismiss: { dismiss() }) {
            PackedPhotosSheet(target: .consignment(consignment.id), title: consignment.title) {
                showingPackedPhotos = false
            }
            .paperSheet(detents: [.large])
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: PaperSpace.s) {
            HStack(spacing: PaperSpace.s) {
                if let ref = consignment.jobRef {
                    Code(ref, color: PaperColor.ink, size: 14)
                }
                Text(viewModel.manifestName).paperType(.footnote).foregroundStyle(PaperColor.secondary).lineLimit(1)
            }
            Text(consignment.title)
                .paperType(.largeTitle)
                .foregroundStyle(PaperColor.ink)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
    }

    /// The boxes didn't load: show nothing as zero.
    private var failedEmpty: Bool { viewModel.errorMessage != nil && viewModel.boxes.isEmpty }

    private var summary: some View {
        VStack(alignment: .leading, spacing: PaperSpace.l) {
            let expected = consignment.expectedItemCount
            Headline(
                value: failedEmpty ? "–" : PaperFormat.int(panelsInBoxes),
                unit: expected > 0 ? "of \(PaperFormat.int(expected)) panels in boxes" : "panels in boxes",
                detail: failedEmpty ? nil : "\(Format.count(viewModel.boxes.count, "box", "boxes")) · \(viewModel.openBoxes.count) open"
            )
            if expected > 0 && !failedEmpty {
                PaperBar(Double(panelsInBoxes) / Double(expected),
                         color: panelsInBoxes >= expected ? PaperColor.success : PaperColor.accent, height: 4)
            }
        }
    }

    /// What to do next, once every box is closed: start the next panel box
    /// while panels are still to pack, or finish when they're all in.
    @ViewBuilder
    private var nextStep: some View {
        let expected = consignment.expectedItemCount
        if consignment.status != .complete, !failedEmpty, viewModel.openBoxes.isEmpty, !viewModel.boxes.isEmpty, expected > 0 {
            if panelsInBoxes >= expected {
                Notice(text: "Every panel is in a closed box.", tone: .done, glyph: .check,
                       action: viewModel.isFinishing ? nil : "Finish") {
                    Task { await viewModel.finishConsignment() }
                }
            } else {
                let next = (viewModel.boxes.map(\.boxNumber).max() ?? 0) + 1
                Notice(text: "\(Format.count(expected - panelsInBoxes, "panel")) still to pack.", tone: .progress, glyph: .box,
                       action: isStartingBox ? nil : "Start box \(next)") {
                    startNextPanelBox()
                }
            }
        }
    }

    private func startNextPanelBox() {
        guard !isStartingBox else { return }
        isStartingBox = true
        Task {
            let before = Set(viewModel.boxes.map(\.id))
            await viewModel.createBox(type: .panel, wrappedBy: appState.operatorName, deviceId: appState.deviceId)
            isStartingBox = false
            openedBox = viewModel.boxes.first { !before.contains($0.id) }
        }
    }

    private var addChips: some View {
        VStack(alignment: .leading, spacing: PaperSpace.xs) {
            PaperLabel("Add a box")
            PaperFlowLayout(spacing: PaperSpace.s) {
                ForEach(Box.BoxType.allCases, id: \.self) { type in
                    Button("+ \(type.chipLabel)") {
                        Task {
                            let before = Set(viewModel.boxes.map(\.id))
                            await viewModel.createBox(type: type, wrappedBy: appState.operatorName, deviceId: appState.deviceId)
                            // These close as they're added, so their label is
                            // due now, like a panel box's at Close box.
                            if type.isAutoClose, printOnClose,
                               let added = viewModel.boxes.first(where: { !before.contains($0.id) }) {
                                printLabels([added], numbered: false)
                            }
                        }
                    }
                    .buttonStyle(.paperChip())
                    .accessibilityLabel("Add a \(type.label.lowercased())")
                }
            }
            Text("Fitting kit, runner and rail boxes close as they're added.")
                .paperType(.caption).foregroundStyle(PaperColor.tertiary)
        }
    }
}

// MARK: - Labels

extension BoxListView {
    /// The job's courier when known, else "BJS" from "BJS 24 Oct", the way
    /// the box screen reads it.
    private var courier: String {
        if let known = viewModel.courier, !known.isEmpty { return known }
        let name = viewModel.manifestName
        guard let firstDigit = name.firstIndex(where: \.isNumber) else { return name }
        return String(name[..<firstDigit]).trimmingCharacters(in: .whitespaces)
    }

    private func label(for box: Box, of count: Int?) -> BoxLabel {
        let contents: String
        if let dims = box.boxType.fixedDimensions {
            contents = "\(dims.displaySize) · \(dims.displayWeight)"
        } else {
            contents = Format.count(box.itemCount, "panel")
        }
        return BoxLabel(customer: consignment.title, reference: consignment.jobRef, boxKind: box.boxType.label,
                        boxNumber: box.boxNumber, boxCount: count, contents: contents, courier: courier)
    }

    /// One page per box, straight to the label printer. "Box 2 of 5" only
    /// when every box is printed together, because only then is 5 known.
    private func printLabels(_ boxes: [Box], numbered: Bool) {
        let sorted = boxes.sorted { $0.boxNumber < $1.boxNumber }
        let pages = sorted.map { AnyView(label(for: $0, of: numbered ? viewModel.boxes.count : nil)) }
        Task {
            let outcome = await LabelPrinter.shared.print(pages, jobName: "\(consignment.title) labels")
            if case .printed(let name) = outcome, pages.count > 1 {
                toaster.show("\(pages.count) labels sent to \(name)")
            } else if let message = outcome.message {
                toaster.show(message)
            }
        }
    }
}

struct BoxRow: View {
    let box: Box

    private var detail: String {
        if let dims = box.boxType.fixedDimensions {
            return "\(dims.displaySize) · \(dims.displayWeight)"
        }
        return Format.count(box.itemCount, "panel")
    }

    var body: some View {
        RowContainer {
            HStack(alignment: .center, spacing: PaperSpace.m) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(box.title).paperType(.body).foregroundStyle(PaperColor.ink)
                    Text(detail).paperType(.footnote, numeric: true).foregroundStyle(PaperColor.secondary).lineLimit(1)
                }
                Spacer(minLength: PaperSpace.m)
                FreshSeal(boxId: box.id)
                VStack(alignment: .trailing, spacing: 3) {
                    StatusText(box.isClosed ? "Closed" : "Open", tone: box.isClosed ? .done : .progress)
                    if box.isClosed, let by = box.wrappedBy, !by.isEmpty {
                        Text("Wrapped by \(by)").paperType(.caption).foregroundStyle(PaperColor.tertiary).lineLimit(1)
                    }
                }
                PaperIcon(.chevronRight, size: 14, color: PaperColor.faint)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

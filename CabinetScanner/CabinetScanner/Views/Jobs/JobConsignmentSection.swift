import CabinetDesign
import PhotosUI
import SwiftUI

// MARK: - Courier consignment, from the job page
//
// A "manual manifest" is the consignment for one job: one customer, one
// courier, a handful of boxes. 554 of them exist and every one was created by
// typing a name at the bench.
//
// Raising one here fills that name in and links it back to the job, which is
// what lets finishing it move the job on in ShopVOX instead of somebody
// remembering to.
//
// The name is a suggestion, not a rule. It follows the shape the bench has
// been typing — "Dean Crowe - #12740", customer and Shopify order number, the
// form 496 of 530 named consignments already use — and stays editable.

@MainActor
final class JobConsignmentViewModel: ObservableObject {

    @Published private(set) var info: CourierConsignmentInfo?
    @Published private(set) var isLoading = false
    /// The first read has finished, consignments and panel packing both:
    /// what to offer can be decided now, not on half the answer.
    @Published private(set) var hasLoaded = false
    @Published private(set) var isWorking = false
    @Published var errorMessage: String?

    /// The finished outcome, kept on screen until dismissed. Completing a step
    /// in ShopVOX cannot be undone, so what happened must be readable.
    @Published var finishResult: CourierConsignmentFinished?

    @Published var name: String = ""
    @Published var courier: String = ""

    /// Whether the job can be packed panel by panel from its own ERP export.
    /// Nil until read, and left nil when the read fails: the manual
    /// consignment still works without it.
    @Published private(set) var packing: JobPackingStatus?
    @Published private(set) var isStartingPacking = false
    @Published var packingError: String?

    let jobId: String
    private let service: JobIndexService

    /// What the bench actually uses, by volume: APC on 504 of 554.
    let couriers = ["APC", "Collection", "Other"]

    /// The courier last filled in from ShopVOX: one still showing it wasn't
    /// chosen by hand, so it follows ShopVOX.
    private var lastSuggestedCourier = ""

    /// "APC Next Day" is APC; "Collect From Us" is Collection; anything else
    /// is left for the person to choose.
    static func courier(for method: String?, from couriers: [String]) -> String {
        guard let method, !method.isEmpty else { return "" }
        if method.localizedCaseInsensitiveContains("collect") { return couriers.contains("Collection") ? "Collection" : "" }
        return couriers.first { method.localizedCaseInsensitiveContains($0) } ?? ""
    }

    /// The carrier a ShopVOX shipping method means, named as the Ops server
    /// names it (`carrierOf` in cabinet-lab2): "APC", "BJS", "Collection"…
    static func carrier(of method: String?) -> String? {
        let m = (method ?? "").trimmingCharacters(in: .whitespaces)
        if m.isEmpty { return nil }
        func word(_ w: String) -> Bool { m.range(of: "\\b\(w)\\b", options: [.regularExpression, .caseInsensitive]) != nil }
        if word("apc") { return "APC" }
        if word("bjs") { return "BJS" }
        if m.localizedCaseInsensitiveContains("collect") { return "Collection" }
        if m.range(of: "in[\\s-]?house", options: [.regularExpression, .caseInsensitive]) != nil { return "Our van" }
        if word("elite") { return "Elite" }
        return m
    }

    init(jobId: String, service: JobIndexService = JobIndexService()) {
        self.jobId = jobId
        self.service = service
    }

    var openConsignment: CourierConsignment? { info?.openConsignment }
    var existing: [CourierConsignment] { info?.existing ?? [] }
    var canCompleteSteps: Bool { info?.canCompleteSteps ?? false }

    var canPackPanels: Bool { packing?.isAvailable == true }

    func load() async {
        isLoading = true
        async let packingRead = try? service.packingStatus(jobId: jobId)
        do {
            let loaded = try await service.consignmentInfo(jobId: jobId)
            info = loaded
            if name.isEmpty { name = loaded.suggestedName }
            // Match the ShopVOX shipping method to a courier we use, and
            // otherwise leave it for the person to choose rather than
            // guessing at a carrier. Follow it when it changes in ShopVOX
            // (BJS to APC, say) unless the person picked one themselves.
            let suggested = Self.courier(for: loaded.suggestedCourier, from: couriers)
            if courier.isEmpty || courier == lastSuggestedCourier { courier = suggested }
            lastSuggestedCourier = suggested
            errorMessage = nil
        } catch {
            errorMessage = (error as? JobIndexError)?.errorDescription ?? error.localizedDescription
        }
        packing = await packingRead
        isLoading = false
        hasLoaded = true
    }

    /// Start or carry on packing the job against its panel labels. Asked
    /// afresh every time: once the job is ticked onto a courier manifest, the
    /// packing manifest it started on is gone.
    func startPacking() async -> PanelPacking? {
        guard !isStartingPacking else { return nil }
        isStartingPacking = true
        packingError = nil
        defer { isStartingPacking = false }

        do {
            let started = try await service.startPacking(jobId: jobId)
            guard let target = started.panelPacking(courier: Self.carrier(of: info?.suggestedCourier)) else {
                packingError = started.error ?? "Couldn't start packing. Try again in a moment."
                HapticService.error()
                return nil
            }
            return target
        } catch {
            packingError = (error as? JobIndexError)?.errorDescription ?? error.localizedDescription
            HapticService.error()
            return nil
        }
    }

    /// Re-read after coming back from the boxes, for the panel count.
    func refreshPacking() async {
        if let read = try? await service.packingStatus(jobId: jobId) { packing = read }
    }

    func create() async {
        guard !isWorking, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        isWorking = true
        errorMessage = nil

        do {
            let created = try await service.createConsignment(
                jobId: jobId,
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                courier: courier.isEmpty ? nil : courier,
                note: nil
            )
            if !created.ok { errorMessage = created.error ?? "Could not raise the consignment." }
            await load()
        } catch {
            errorMessage = (error as? JobIndexError)?.errorDescription ?? error.localizedDescription
        }

        isWorking = false
    }

    func finish(_ consignment: CourierConsignment) async {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil

        do {
            let result = try await service.finishConsignment(jobId: jobId, manifestId: consignment.id)
            finishResult = result
            if result.ok, result.finished != false {
                // No box count on this page, so the moment claims none.
                MomentCenter.shared.play(FinishMoment(
                    name: consignment.manifestName,
                    boxCount: nil,
                    movedJobOn: result.stepsCompleted == true && result.alreadyCompleted != true
                ))
            } else {
                HapticService.error()
            }
            await load()
        } catch {
            errorMessage = (error as? JobIndexError)?.errorDescription ?? error.localizedDescription
        }

        isWorking = false
    }
}

// MARK: - One model for the page
//
// The quick action at the top of the job page and the section further down
// show the same consignments, so they share one view model: raising one at
// the top shows in the section straight away.

/// Owns the job's consignment model and hands it to everything below.
/// Keyed on the job, so a page reused for another job starts afresh.
struct JobConsignmentScope<Content: View>: View {
    @StateObject private var viewModel: JobConsignmentViewModel
    @ViewBuilder var content: () -> Content

    init(jobId: String, @ViewBuilder content: @escaping () -> Content) {
        _viewModel = StateObject(wrappedValue: JobConsignmentViewModel(jobId: jobId))
        self.content = content
    }

    var body: some View {
        content()
            .environmentObject(viewModel)
            .task { await viewModel.load() }
            .onReceive(NotificationCenter.default.publisher(for: .courierConsignmentsChanged)) { _ in
                Task { await viewModel.load() }
            }
    }
}

/// Where the box screens open for a job packed panel by panel.
struct PanelPacking: Hashable, Identifiable {
    let consignment: Consignment
    let manifestId: String
    let manifestName: String
    /// "BJS", "APC": the job's own courier, for the box labels. A packing
    /// manifest is named after the job ("PACKING SO 1234"), so the courier
    /// can't be read from its name the way a courier manifest's can.
    var courier: String?

    var id: String { consignment.id }
}

// MARK: - Quick action, near the top

/// "Raise courier consignment", as a button you can't miss, under the step
/// action. Once one is open it becomes "Pack boxes", straight to its boxes.
struct CourierQuickAction: View {
    @EnvironmentObject private var viewModel: JobConsignmentViewModel
    @State private var showingRaise = false
    @State private var packing: ManualManifest?
    @State private var panelPacking: PanelPacking?

    var body: some View {
        Group {
            if let open = viewModel.openConsignment {
                VStack(alignment: .leading, spacing: PaperSpace.xs) {
                    Button {
                        packing = open.manualManifest(jobId: viewModel.jobId)
                    } label: {
                        Label { Text("Pack boxes") } icon: { PaperIcon(.box, size: 18, color: PaperColor.paper) }
                    }
                    .buttonStyle(.paperPill(.ink, .large, fullWidth: true))
                    Text("\(open.manifestName)\(open.courier.map { " · \($0)" } ?? "") is open")
                        .paperType(.footnote)
                        .foregroundStyle(PaperColor.secondary)
                        .lineLimit(1)
                }
            } else if let status = viewModel.packing, status.isAvailable {
                panelPackingAction(status)
            } else if viewModel.info != nil {
                raiseButton
            }
        }
        .sheet(isPresented: $showingRaise) {
            RaiseConsignmentSheet { created in
                showingRaise = false
                // Straight on to packing it.
                if created { packing = viewModel.openConsignment?.manualManifest(jobId: viewModel.jobId) }
            }
            .environmentObject(viewModel)
            .paperSheet(detents: [.medium, .large])
        }
        .navigationDestination(item: $packing) { manifest in
            ManualManifestScreen(manifest: manifest, backLabel: "Job")
        }
        .navigationDestination(item: $panelPacking) { target in
            BoxListView(
                consignment: target.consignment,
                manifestId: target.manifestId,
                manifestName: target.manifestName,
                courier: target.courier,
                back: "Job"
            )
        }
        .onChange(of: panelPacking) { _, now in
            if now == nil { Task { await viewModel.refreshPacking() } }
        }
    }

    private var raiseButton: some View {
        Button {
            showingRaise = true
        } label: {
            Label { Text("Raise courier consignment") } icon: { PaperIcon(.truck, size: 18) }
        }
        .buttonStyle(.paperPill(.outline, .large, fullWidth: true))
    }

    /// The job's ERP export has panel labels, so it's packed against its own
    /// parts, on the same box screens as a courier manifest.
    private func panelPackingAction(_ status: JobPackingStatus) -> some View {
        let started = (status.packed ?? 0) > 0
        return VStack(alignment: .leading, spacing: PaperSpace.xs) {
            Button {
                Task { panelPacking = await viewModel.startPacking() }
            } label: {
                if viewModel.isStartingPacking {
                    ProgressView().tint(PaperColor.paper)
                } else {
                    Label { Text(started ? "Carry on packing" : "Start packing") } icon: {
                        PaperIcon(.box, size: 18, color: PaperColor.paper)
                    }
                }
            }
            .buttonStyle(.paperPill(.ink, .large, fullWidth: true))
            .disabled(viewModel.isStartingPacking)

            Text(packingLine(status))
                .paperType(.footnote)
                .foregroundStyle(PaperColor.secondary)
                .lineLimit(2)

            if let error = viewModel.packingError {
                Notice(text: error, tone: .held).padding(.top, PaperSpace.xs)
            }

            // For when the export is wrong, or the job ships some other way.
            Button("Raise a manual consignment instead") { showingRaise = true }
                .buttonStyle(.paperText(PaperColor.secondary, .footnote, weight: .semibold))
                .padding(.top, PaperSpace.xxs)
        }
    }

    private func packingLine(_ status: JobPackingStatus) -> String {
        var parts: [String] = []
        if let expected = status.expected {
            parts.append("\(PaperFormat.int(status.packed ?? 0)) of \(PaperFormat.int(expected)) panels packed")
        } else {
            parts.append("Panel by panel, from the job's ERP export")
        }
        if status.state == "on-manifest", let code = status.manifestCode {
            parts.append("on \(code)")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Raise sheet

struct RaiseConsignmentSheet: View {
    @EnvironmentObject private var viewModel: JobConsignmentViewModel
    /// Called with true once a consignment has been raised.
    let onDone: (Bool) -> Void

    private var canRaise: Bool {
        !viewModel.isWorking && !viewModel.name.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        SheetScreen("Courier consignment") {
            VStack(alignment: .leading, spacing: PaperSpace.xl) {
                // Named after the customer and their order, because that is
                // how these get searched for afterwards.
                PaperUnderlineField("Consignment name", text: $viewModel.name)
                    .autocorrectionDisabled()
                    .padding(.top, PaperSpace.l)

                VStack(alignment: .leading, spacing: PaperSpace.s) {
                    PaperLabel("Courier")
                    PaperChips(viewModel.couriers, label: { $0 }, isSelected: { $0 == viewModel.courier }) { option in
                        viewModel.courier = viewModel.courier == option ? "" : option
                    }
                }

                if let open = viewModel.openConsignment {
                    // A job can legitimately ship in two parts, so this warns
                    // rather than blocks — but nobody should raise a second by
                    // accident.
                    Notice(
                        text: "\u{201C}\(open.manifestName)\u{201D} is already open for this job. Raising another is fine if it's shipping in two parts.",
                        tone: .soon
                    )
                }

                if let error = viewModel.errorMessage {
                    Notice(text: error, tone: .held)
                }

                Button {
                    Task {
                        await viewModel.create()
                        if viewModel.errorMessage == nil { onDone(true) }
                    }
                } label: {
                    if viewModel.isWorking {
                        ProgressView().tint(PaperColor.onAccent)
                    } else {
                        Text("Raise and start packing")
                    }
                }
                .buttonStyle(.paperPill(.accent, .floor, fullWidth: true))
                .disabled(!canRaise)

                Text(viewModel.canCompleteSteps
                     ? "Finishing it later completes Pack & Wrap and then Despatch in ShopVOX."
                     : "Boxes are packed against it in the Packing tab.")
                    .paperType(.footnote)
                    .foregroundStyle(PaperColor.tertiary)
            }
        }
    }
}

// MARK: - The section, further down

struct JobConsignmentSection: View {
    @EnvironmentObject private var viewModel: JobConsignmentViewModel
    @State private var confirmingFinish: CourierConsignment?
    @State private var showingRaise = false

    /// With none raised and nothing to report there's nothing to say here: the
    /// button at the top of the page is the way to raise one.
    private var hasAnythingToShow: Bool {
        !viewModel.existing.isEmpty || viewModel.errorMessage != nil || viewModel.finishResult != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hasAnythingToShow {
                sectionContent.section()
            }
        }
        .sheet(isPresented: $showingRaise) {
            RaiseConsignmentSheet { _ in showingRaise = false }
                .environmentObject(viewModel)
                .paperSheet(detents: [.medium, .large])
        }
        .confirmationDialog(
            "Finish this consignment?",
            isPresented: Binding(
                get: { confirmingFinish != nil },
                set: { if !$0 { confirmingFinish = nil } }
            ),
            titleVisibility: .visible,
            presenting: confirmingFinish
        ) { consignment in
            Button("Finish and complete the job") {
                Task { await viewModel.finish(consignment) }
                confirmingFinish = nil
            }
            Button("Cancel", role: .cancel) { confirmingFinish = nil }
        } message: { _ in
            Text(
                viewModel.canCompleteSteps
                    ? "This closes the consignment and completes Pack & Wrap and then Despatch in ShopVOX. Neither can be undone from the app, and completing Despatch drafts the customer's despatch email."
                    : "This closes the consignment. There is no ShopVOX job behind this record, so no step will be completed."
            )
        }
    }

    private var sectionContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaperSectionHeader("Courier consignment")

            ForEach(viewModel.existing) { consignment in
                CourierConsignmentRow(
                    consignment: consignment,
                    jobId: viewModel.jobId,
                    isWorking: viewModel.isWorking,
                    finish: { confirmingFinish = consignment }
                )
            }

            if !viewModel.existing.isEmpty {
                // A second one, for a job shipping in two parts.
                Button("Raise another consignment") { showingRaise = true }
                    .buttonStyle(.paperText(PaperColor.ink, .subhead, weight: .semibold))
                    .disabled(viewModel.isLoading)
                    .padding(.top, PaperSpace.xs)
            }

            if let error = viewModel.errorMessage, !showingRaise {
                Notice(text: error, tone: .soon).padding(.top, PaperSpace.m)
            }

            if let result = viewModel.finishResult {
                FinishOutcome(result: result) { viewModel.finishResult = nil }
                    .padding(.top, PaperSpace.m)
            }

            if viewModel.info != nil, !viewModel.canCompleteSteps {
                Text("This record has no ShopVOX job behind it, so finishing a consignment will not complete any step.")
                    .paperType(.footnote)
                    .foregroundStyle(PaperColor.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, PaperSpace.m)
            }
        }
    }
}

extension CourierConsignment {
    /// The consignment as the Packing tab knows it, linked to its job so
    /// finishing it there moves the job on too.
    func manualManifest(jobId: String) -> ManualManifest {
        let created = createdAt.flatMap {
            ISO8601DateFormatter.withFractions.date(from: $0) ?? ISO8601DateFormatter().date(from: $0)
        } ?? Date()
        var m = ManualManifest(
            id: id,
            manifestName: manifestName,
            courier: courier,
            status: isOpen ? .open : .finished,
            note: nil,
            createdAt: created,
            updatedAt: created
        )
        m.jobIndexId = jobId
        return m
    }
}

// MARK: - Rows

private struct CourierConsignmentRow: View {
    let consignment: CourierConsignment
    let jobId: String
    let isWorking: Bool
    let finish: () -> Void

    private var manifest: ManualManifest { consignment.manualManifest(jobId: jobId) }

    var body: some View {
        VStack(alignment: .leading, spacing: PaperSpace.s) {
            HStack(alignment: .firstTextBaseline, spacing: PaperSpace.m) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(consignment.manifestName).paperType(.body).foregroundStyle(PaperColor.ink)
                    if let courier = consignment.courier {
                        Text(courier).paperType(.footnote).foregroundStyle(PaperColor.secondary)
                    }
                }
                Spacer(minLength: PaperSpace.m)
                StatusText(consignment.isOpen ? "Open" : "Finished", tone: consignment.isOpen ? .progress : .done)
            }

            if consignment.isOpen {
                HStack(spacing: PaperSpace.m) {
                    // Straight to its boxes, rather than finding it again in
                    // the Packing tab.
                    NavigationLink {
                        ManualManifestScreen(manifest: manifest, backLabel: "Job")
                    } label: {
                        Text("Pack boxes")
                    }
                    .buttonStyle(.paperPill(.ink, .compact))
                    Button("Finish consignment", action: finish)
                        .buttonStyle(.paperPill(.outline, .compact))
                        .disabled(isWorking)
                }
            } else if consignment.hasMovedTheJobOn {
                Text("Completed the job's steps in ShopVOX.")
                    .paperType(.caption)
                    .foregroundStyle(PaperColor.tertiary)
            }
        }
        .padding(.vertical, PaperSpace.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { PaperHairline(color: PaperColor.hairlineSoft) }
    }
}

/// What ShopVOX did about each step. Shown per step rather than as one verdict:
/// "Pack & Wrap done, Despatch refused" is the case somebody has to act on.
private struct FinishOutcome: View {
    let result: CourierConsignmentFinished
    let dismiss: () -> Void

    private var tone: Tone { result.stepsCompleted == true ? .done : .soon }

    var body: some View {
        VStack(alignment: .leading, spacing: PaperSpace.s) {
            HStack(alignment: .firstTextBaseline, spacing: PaperSpace.m) {
                StatusText(result.message ?? (result.stepsCompleted == true ? "Done." : "Finished."), tone: tone, style: .subhead, lineLimit: nil)
                Spacer(minLength: PaperSpace.s)
                Button(action: dismiss) {
                    PaperIcon(.close, size: 12, lineWidth: 2, color: PaperColor.secondary)
                }
                .buttonStyle(.paperIcon)
                .accessibilityLabel("Dismiss")
            }
            ForEach(result.steps ?? []) { step in
                StatusText(step.message, tone: step.ok ? .done : .held, style: .footnote, lineLimit: nil)
            }
        }
        .padding(.leading, PaperSpace.l)
        .padding(.vertical, PaperSpace.s)
        .background(tone.soft, in: RoundedRectangle(cornerRadius: 12))
    }
}

private extension ISO8601DateFormatter {
    static let withFractions: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

// MARK: - Packing photos
//
// A photo or two of the consignment once it's packed, as the bench used to
// take in the ShopVOX app: for a damage claim, or "was it in the box?". On the
// job screen, and offered when a consignment is finished.

@MainActor
final class PackingPhotosViewModel: ObservableObject {
    let target: PackingPhotoTarget
    @Published private(set) var photos: [PackingPhoto] = []
    @Published private(set) var hasLoaded = false
    @Published private(set) var isUploading = false
    @Published var problem: String?

    private let service = JobIndexService()

    init(target: PackingPhotoTarget) {
        self.target = target
    }

    func load() async {
        do {
            photos = try await service.packingPhotos(target)
            problem = nil
        } catch {
            // Not there yet on an older server: say nothing, offer nothing.
            if case .missingRoute? = error as? JobIndexError { photos = [] } else { problem = describe(error) }
        }
        hasLoaded = true
    }

    func upload(_ image: UIImage) async {
        isUploading = true
        defer { isUploading = false }
        guard let jpeg = await Task.detached(priority: .userInitiated, operation: { KitPhotoEncoder.jpeg(from: image) }).value else {
            problem = "That photo couldn't be prepared. Take it again."
            return
        }
        do {
            photos.append(try await service.uploadPackingPhoto(target, jpeg: jpeg))
            problem = nil
            HapticService.success()
        } catch {
            problem = describe(error)
            HapticService.error()
        }
    }

    func delete(_ photo: PackingPhoto) async {
        do {
            try await service.deletePackingPhoto(target, photo: photo)
            photos.removeAll { $0.id == photo.id }
            problem = nil
        } catch {
            problem = describe(error)
        }
    }

    private func describe(_ error: Error) -> String {
        if case .missingRoute? = error as? JobIndexError { return "Packing photos aren't on the server yet." }
        return (error as? JobIndexError)?.errorDescription ?? error.localizedDescription
    }
}

/// Fetched with the device's token and kept for the session.
@MainActor
private enum PackingPhotoCache {
    static let images = NSCache<NSString, UIImage>()
    static let service = JobIndexService()
}

private struct PackingPhotoImage: View {
    let target: PackingPhotoTarget
    let photo: PackingPhoto
    var contentMode: ContentMode = .fill

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            PaperColor.segment
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else if failed {
                PaperIcon(.alert, size: 18, color: PaperColor.tertiary)
            } else {
                ProgressView().tint(PaperColor.secondary)
            }
        }
        .task(id: photo.id) {
            if let cached = PackingPhotoCache.images.object(forKey: photo.id as NSString) {
                image = cached
                return
            }
            do {
                let data = try await PackingPhotoCache.service.packingPhotoData(target, photo: photo)
                guard let loaded = UIImage(data: data) else { throw JobIndexError.server(-1) }
                PackingPhotoCache.images.setObject(loaded, forKey: photo.id as NSString)
                image = loaded
            } catch {
                failed = !Task.isCancelled
            }
        }
    }
}

/// The photos, a grid, and Take a photo / Choose from library, with photos of
/// its own: for a screen with one place to add them.
struct PackingPhotosSection: View {
    @StateObject private var viewModel: PackingPhotosViewModel
    private let prompt: String?
    private let quietWhenEmpty: Bool

    init(target: PackingPhotoTarget, prompt: String? = nil, quietWhenEmpty: Bool = false) {
        _viewModel = StateObject(wrappedValue: PackingPhotosViewModel(target: target))
        self.prompt = prompt
        self.quietWhenEmpty = quietWhenEmpty
    }

    var body: some View {
        PackingPhotosPanel(prompt: prompt, quietWhenEmpty: quietWhenEmpty)
            .environmentObject(viewModel)
            .task { await viewModel.load() }
    }
}

/// One set of packing photos shared down a screen: the job page adds them from
/// a button near the top and shows them further down.
struct PackingPhotosScope<Content: View>: View {
    @StateObject private var viewModel: PackingPhotosViewModel
    @ViewBuilder var content: () -> Content

    init(target: PackingPhotoTarget, @ViewBuilder content: @escaping () -> Content) {
        _viewModel = StateObject(wrappedValue: PackingPhotosViewModel(target: target))
        self.content = content
    }

    var body: some View {
        content()
            .environmentObject(viewModel)
            .task { await viewModel.load() }
    }
}

private var cameraAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

/// The camera and the photo library, uploading whatever comes back.
private struct PackingPhotoPickers: ViewModifier {
    @EnvironmentObject private var viewModel: PackingPhotosViewModel
    @Binding var showingCamera: Bool
    @Binding var showingLibrary: Bool
    @State private var libraryItem: PhotosPickerItem?

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: $showingCamera) {
                KitCameraView { image in
                    showingCamera = false
                    if let image { Task { await viewModel.upload(image) } }
                }
                .ignoresSafeArea()
            }
            .photosPicker(isPresented: $showingLibrary, selection: $libraryItem, matching: .images)
            .onChange(of: libraryItem) { _, item in
                guard let item else { return }
                libraryItem = nil
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                        await viewModel.upload(image)
                    }
                }
            }
    }
}

/// "Add packing photo", as easy to reach as "Raise courier consignment" and
/// just under it on the job page. The photos show in the section further down.
struct PackingPhotoQuickAction: View {
    @EnvironmentObject private var viewModel: PackingPhotosViewModel
    @State private var choosing = false
    @State private var showingCamera = false
    @State private var showingLibrary = false
    /// A failed read stays quiet until somebody tries to add one.
    @State private var tried = false

    var body: some View {
        VStack(alignment: .leading, spacing: PaperSpace.xs) {
            Button {
                tried = true
                if cameraAvailable { choosing = true } else { showingLibrary = true }
            } label: {
                if viewModel.isUploading {
                    ProgressView().tint(PaperColor.secondary)
                } else {
                    Label { Text("Add packing photo") } icon: { PaperIcon(.camera, size: 18) }
                }
            }
            .buttonStyle(.paperPill(.outline, .large, fullWidth: true))
            .disabled(viewModel.isUploading)

            if !viewModel.photos.isEmpty {
                Text("\(Format.count(viewModel.photos.count, "packing photo")) on the job")
                    .paperType(.footnote, numeric: true)
                    .foregroundStyle(PaperColor.secondary)
            }
            // With photos showing, the section below says it instead.
            if tried, viewModel.photos.isEmpty, let problem = viewModel.problem {
                Notice(text: problem, tone: .soon).padding(.top, PaperSpace.xs)
            }
        }
        .confirmationDialog("Add a packing photo", isPresented: $choosing, titleVisibility: .hidden) {
            Button("Take a photo") { showingCamera = true }
            Button("Choose from library") { showingLibrary = true }
            Button("Cancel", role: .cancel) {}
        }
        .modifier(PackingPhotoPickers(showingCamera: $showingCamera, showingLibrary: $showingLibrary))
    }
}

/// The photos, a grid, and (unless the screen adds them elsewhere) Take a
/// photo / Choose from library.
struct PackingPhotosPanel: View {
    @EnvironmentObject private var viewModel: PackingPhotosViewModel
    /// Above the grid, e.g. "Packed. Take a photo of the boxes before they go."
    var prompt: String? = nil
    /// On the job screen, say nothing until there are photos or one is wanted.
    var quietWhenEmpty: Bool = false
    /// Added from a button elsewhere on the screen: show only the photos.
    var addsElsewhere: Bool = false

    @State private var showingCamera = false
    @State private var showingLibrary = false
    @State private var viewing: PackingPhoto?
    @State private var deleting: PackingPhoto?
    @State private var expanded = false

    var body: some View {
        if addsElsewhere && viewModel.photos.isEmpty {
            EmptyView()
        } else {
            panel
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaperSectionHeader("Packing photos") {
                if !viewModel.photos.isEmpty {
                    Text(PaperFormat.int(viewModel.photos.count)).paperType(.footnote, numeric: true).foregroundStyle(PaperColor.tertiary)
                }
            }
            if let prompt {
                Text(prompt)
                    .paperType(.subhead)
                    .foregroundStyle(PaperColor.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, PaperSpace.xs)
            }
            // On the job screen a failed read says nothing until a photo's wanted.
            if let problem = viewModel.problem, !quietWhenEmpty || expanded || !viewModel.photos.isEmpty {
                Notice(text: problem, tone: .soon).padding(.top, PaperSpace.s)
            }
            if !viewModel.photos.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: PaperSpace.s)], spacing: PaperSpace.s) {
                    ForEach(viewModel.photos) { photo in
                        Button {
                            viewing = photo
                        } label: {
                            PackingPhotoImage(target: viewModel.target, photo: photo)
                                .frame(minWidth: 0, maxWidth: .infinity)
                                .aspectRatio(1, contentMode: .fill)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Packing photo taken by \(photo.takenByName)")
                        .contextMenu {
                            Button("Delete photo", role: .destructive) { deleting = photo }
                        }
                    }
                }
                .padding(.top, PaperSpace.m)
            }
            if addsElsewhere {
                EmptyView()
            } else if !quietWhenEmpty || !viewModel.photos.isEmpty || expanded {
                buttons.padding(.top, PaperSpace.m)
            } else if viewModel.hasLoaded {
                Button("Add a photo of the packed consignment") { expanded = true }
                    .buttonStyle(.paperText(PaperColor.ink, .subhead, weight: .medium))
                    .frame(minHeight: 44)
            }
        }
        .modifier(PackingPhotoPickers(showingCamera: $showingCamera, showingLibrary: $showingLibrary))
        .sheet(item: $viewing) { photo in
            SheetScreen("Packing photo") {
                VStack(alignment: .leading, spacing: PaperSpace.m) {
                    PackingPhotoImage(target: viewModel.target, photo: photo, contentMode: .fit)
                        .frame(minHeight: 280)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    Text(takenLine(photo)).paperType(.footnote, numeric: true).foregroundStyle(PaperColor.secondary)
                    Button("Delete photo", role: .destructive) {
                        viewing = nil
                        deleting = photo
                    }
                    .buttonStyle(.paperText(PaperColor.danger, .subhead, weight: .medium))
                }
                .padding(.top, PaperSpace.m)
            }
            .paperSheet()
        }
        .confirmationDialog("Delete this packing photo?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible,
                            presenting: deleting) { photo in
            Button("Delete photo", role: .destructive) { Task { await viewModel.delete(photo) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It comes off the job on Cabinet Lab too.")
        }
    }

    private var buttons: some View {
        HStack(spacing: PaperSpace.m) {
            if cameraAvailable {
                Button(viewModel.photos.isEmpty ? "Take a photo" : "Take another") { showingCamera = true }
                    .buttonStyle(.paperPill(.outline, .regular, fullWidth: true))
            }
            Button("From library") { showingLibrary = true }
                .buttonStyle(.paperPill(.outline, .regular, fullWidth: true))
        }
        .disabled(viewModel.isUploading)
        .overlay {
            if viewModel.isUploading { ProgressView().tint(PaperColor.secondary) }
        }
    }

    private func takenLine(_ photo: PackingPhoto) -> String {
        let when = DateFormatters.parseISO8601(photo.takenAt).map { Format.when($0) }
        return ["Taken by \(photo.takenByName)", when].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Offered when a consignment is finished: photos, then Done.
struct PackedPhotosSheet: View {
    let target: PackingPhotoTarget
    let title: String
    let onDone: () -> Void

    var body: some View {
        SheetScreen("Packed") {
            VStack(alignment: .leading, spacing: PaperSpace.l) {
                Notice(text: "\(title) is finished.", tone: .done, glyph: .check)
                PackingPhotosSection(target: target, prompt: "Take a photo or two of the packed consignment before it goes: they're kept on the job for any damage claim.")
                Button("Done", action: onDone)
                    .buttonStyle(.paperPill(.accent, .large, fullWidth: true))
                    .padding(.top, PaperSpace.l)
            }
            .padding(.top, PaperSpace.m)
        }
    }
}

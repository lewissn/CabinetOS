import CabinetDesign
import SwiftUI

// MARK: - Packing home
//
// The warehouse's own work first: carry on with the last box, then the
// manifests for the chosen type. BJS and courier manifests sit under one
// segmented control rather than behind two tiles.

struct PackagingHomeView: View {
    @StateObject private var viewModel = PackagingHomeViewModel()
    @StateObject private var apcVM = APCDeadlineViewModel()
    @StateObject private var bjs = ManifestListViewModel()
    @StateObject private var courier = ManualManifestListViewModel()
    @StateObject private var jobPacking = JobPackingListViewModel()
    /// A job's own packing, opened from "Packing from the job".
    @State private var jobPackingTarget: PanelPacking?
    @EnvironmentObject var appState: AppState
    @State private var resumeTarget: ResumeTarget?
    @State private var scanningLabel = false
    @State private var packTarget: JobLabelTarget?
    @AppStorage("packing.mode") private var mode: PackagingSection = .bjs

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ScreenTitle("Packing") {
                    HStack(spacing: PaperSpace.xs) {
                        // Scan to pack: a job label straight to its boxes.
                        BarIcon(glyph: .qr, label: "Scan a job label to pack it") { scanningLabel = true }
                        BarIcon(glyph: .station, label: "Station setup") {
                            appState.isStationConfigured = false
                        }
                    }
                }
                stationLine

                if let resume = viewModel.resume {
                    resumeButton(resume)
                        .section(top: PaperSpace.xxl)
                }

                if apcVM.shouldShow {
                    APCDeadlineBannerView(viewModel: apcVM)
                        .section(top: PaperSpace.xxl)
                }

                // Started from a job's page, so on no manifest below until
                // the office ticks the job onto one.
                if !jobPacking.jobs.isEmpty {
                    JobPackingList(viewModel: jobPacking) { jobPackingTarget = $0 }
                        .section(top: PaperSpace.xxl)
                }

                PaperSegmented([(PackagingSection.bjs, "BJS manifests"), (.courier, "Courier")],
                               selection: $mode, accessibilityLabel: "Manifest type")
                    .section(top: PaperSpace.xxl)

                Group {
                    switch mode {
                    case .bjs: BJSManifestList(viewModel: bjs)
                    case .courier: CourierManifestList(viewModel: courier)
                    }
                }
                .section(top: PaperSpace.xxl)
            }
            .screen()
            .padding(.bottom, 120)
        }
        .paperRootScreen()
        // Through holders that own their view model, so this screen
        // re-rendering (the APC countdown ticks every 30 s) never hands a
        // pushed screen a fresh, empty one.
        .navigationDestination(for: Manifest.self) { manifest in
            ConsignmentListScreen(manifest: manifest)
        }
        .navigationDestination(for: ManualManifest.self) { manifest in
            ManualManifestScreen(manifest: manifest)
        }
        .navigationDestination(item: $packTarget) { target in
            PackJobScreen(target: target)
        }
        .navigationDestination(item: $jobPackingTarget) { target in
            BoxListView(
                consignment: target.consignment,
                manifestId: target.manifestId,
                manifestName: target.manifestName,
                courier: target.courier,
                back: "Packing"
            )
        }
        .onChange(of: jobPackingTarget) { _, now in
            if now == nil { Task { await jobPacking.load() } }
        }
        #if DEBUG
        // Debug builds: launch with `-debugPackSO 9744` to open scan to pack
        // as if that label had been scanned (the simulator has no camera).
        .onAppear {
            if packTarget == nil, let so = UserDefaults.standard.string(forKey: "debugPackSO") {
                packTarget = .salesOrder(so)
            }
        }
        #endif
        .fullScreenCover(isPresented: $scanningLabel) {
            JobLabelScannerView(
                onFound: { target in
                    scanningLabel = false
                    packTarget = target
                },
                onCancel: { scanningLabel = false }
            )
        }
        .navigationDestination(item: $resumeTarget) { target in
            BoxDetailView(
                box: target.box,
                manifestId: target.activity.manifestId,
                consignmentId: target.activity.consignmentId,
                customerName: target.activity.customerName,
                manifestName: target.activity.manifestName
            )
        }
        .sheet(isPresented: $courier.showCreateSheet) {
            CreateManualManifestSheet { name, courierName, note in
                Task { await courier.createManifest(name: name, courier: courierName, note: note) }
            }
            .paperSheet(detents: [.large])
        }
        .overlay(alignment: .bottom) {
            ToastView(message: $courier.toastMessage)
        }
        .refreshable {
            await refreshAll()
        }
        .task {
            await refreshAll()
            apcVM.startCountdown()
        }
        .onAppear {
            // Coming back from a box: the resume target may have changed.
            viewModel.refreshResume()
        }
        .onDisappear {
            apcVM.stopCountdown()
        }
        // Every tab is alive from launch: coming back to Packing is when it
        // reloads, and the countdown only runs while it's on screen.
        .onTabActiveChange { active in
            if active {
                apcVM.startCountdown()
                Task { await refreshAll() }
            } else {
                apcVM.stopCountdown()
            }
        }
    }

    private func refreshAll() async {
        viewModel.refreshResume()
        async let a: () = apcVM.refresh()
        async let b: () = bjs.loadManifests()
        async let c: () = courier.loadManifests()
        async let d: () = jobPacking.load()
        _ = await (a, b, c, d)
    }

    private var stationLine: some View {
        Text(appState.operatorName.isEmpty
             ? "\(appState.stationId.prefix(1).uppercased() + appState.stationId.dropFirst()) station"
             : "\(appState.operatorName) · \(appState.stationId) station")
            .paperType(.footnote)
            .foregroundStyle(PaperColor.secondary)
            .padding(.top, PaperSpace.xxs)
    }

    // MARK: - Resume: the screen's one primary action

    private func resumeButton(_ activity: RecentBoxActivity) -> some View {
        Button {
            resumeTarget = ResumeTarget(activity: activity)
        } label: {
            HStack(spacing: PaperSpace.l) {
                PaperIcon(.scan, size: 26, color: PaperColor.onAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Resume packing").paperType(.headline).foregroundStyle(PaperColor.onAccent)
                    Text("\(activity.customerName) · \(activity.boxType.label.lowercased()) \(activity.boxNumber)")
                        .paperType(.footnote, numeric: true)
                        .foregroundStyle(PaperColor.onAccent.opacity(0.75))
                        .lineLimit(1)
                }
                Spacer(minLength: PaperSpace.s)
                PaperIcon(.arrowRight, size: 18, color: PaperColor.onAccent)
            }
            .padding(.horizontal, PaperSpace.xxl)
            .frame(minHeight: 72)
            .background(PaperColor.accent, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Resume packing, \(activity.customerName), box \(activity.boxNumber)")
    }
}

// MARK: - Packing from the job
//
// A job packed from its own page has a packing manifest of its own, which the
// server leaves out of the manifest lists (they're courier manifests). Listed
// here so the bench can carry on from Packing, not only from the job.

@MainActor
final class JobPackingListViewModel: ObservableObject {
    @Published private(set) var jobs: [ManifestJobRow] = []
    /// The job being opened: starting packing is a round trip.
    @Published private(set) var opening: String?
    @Published var errorMessage: String?

    private let service = JobIndexService()

    /// A failed read keeps the last list and says nothing: the manifests
    /// below still work, and the job's page still opens its packing.
    func load() async {
        if let read = try? await service.jobsBeingPacked() { jobs = read }
    }

    /// The same call as the job page's "Carry on packing", which returns the
    /// packing, or the courier manifest the job has moved to since.
    func open(_ job: ManifestJobRow) async -> PanelPacking? {
        guard opening == nil else { return nil }
        opening = job.jobId
        errorMessage = nil
        defer { opening = nil }

        do {
            let started = try await service.startPacking(jobId: job.jobId)
            if let target = started.panelPacking(courier: job.courier) { return target }
            errorMessage = started.error ?? "Couldn't open \(job.label). Try again in a moment."
        } catch {
            errorMessage = (error as? JobIndexError)?.errorDescription ?? error.localizedDescription
        }
        HapticService.error()
        return nil
    }
}

private struct JobPackingList: View {
    @ObservedObject var viewModel: JobPackingListViewModel
    let onOpen: (PanelPacking) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PaperSectionHeader("Packing from the job") {
                Text("\(viewModel.jobs.count)").paperType(.footnote, numeric: true)
                    .foregroundStyle(PaperColor.tertiary)
            }

            if let error = viewModel.errorMessage {
                Notice(text: error, tone: .held).padding(.bottom, PaperSpace.s)
            }

            ForEach(viewModel.jobs) { job in
                Button {
                    Task {
                        if let target = await viewModel.open(job) { onOpen(target) }
                    }
                } label: {
                    row(job)
                }
                .buttonStyle(.plain)
                .disabled(viewModel.opening != nil)
            }
        }
    }

    private func row(_ job: ManifestJobRow) -> some View {
        RowContainer(verticalPadding: PaperSpace.l) {
            HStack(alignment: .center, spacing: PaperSpace.m) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(job.label).paperType(.body).foregroundStyle(PaperColor.ink).lineLimit(2)
                    Text(detail(job))
                        .paperType(.footnote, numeric: true)
                        .foregroundStyle(PaperColor.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: PaperSpace.m)
                if viewModel.opening == job.jobId {
                    ProgressView()
                } else {
                    PaperIcon(.chevronRight, size: 14, color: PaperColor.faint)
                }
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func detail(_ job: ManifestJobRow) -> String {
        var parts: [String] = []
        if let p = job.packing {
            parts.append("\(PaperFormat.int(p.packed)) of \(PaperFormat.int(p.expected)) panels packed")
        }
        if let courier = job.courier, !courier.isEmpty { parts.append(courier) }
        return parts.isEmpty ? "Packing" : parts.joined(separator: " · ")
    }
}

// MARK: - Destination holders

private struct ConsignmentListScreen: View {
    @StateObject private var viewModel: ConsignmentListViewModel

    init(manifest: Manifest) {
        _viewModel = StateObject(wrappedValue: ConsignmentListViewModel(manifestId: manifest.id, manifestName: manifest.name))
    }

    var body: some View { ConsignmentListView(viewModel: viewModel) }
}

struct ManualManifestScreen: View {
    @StateObject private var viewModel: ManualManifestDetailViewModel
    var backLabel = "Packing"

    init(manifest: ManualManifest, backLabel: String = "Packing") {
        _viewModel = StateObject(wrappedValue: ManualManifestDetailViewModel(manifest: manifest))
        self.backLabel = backLabel
    }

    var body: some View { ManualManifestDetailView(viewModel: viewModel, backLabel: backLabel) }
}

// MARK: - Navigation enum

enum PackagingSection: String, Hashable {
    case bjs
    case courier
}

/// Hashable wrapper so the Resume tile can drive a navigationDestination.
/// Re-derives a `Box` from the persisted `RecentBoxActivity` so we can push
/// straight into BoxDetailView without an extra round-trip.
struct ResumeTarget: Hashable, Identifiable {
    let activity: RecentBoxActivity

    var id: String { activity.boxId }

    var box: Box {
        Box(
            id: activity.boxId,
            consignmentId: activity.consignmentId,
            boxNumber: activity.boxNumber,
            boxType: activity.boxType,
            status: .open,
            itemCount: 0,
            createdAt: activity.openedAt,
            closedAt: nil,
            wrappedAt: nil,
            wrappedBy: nil,
            wrappedByDevice: nil,
            wrapReworkCount: 0
        )
    }

    static func == (lhs: ResumeTarget, rhs: ResumeTarget) -> Bool {
        lhs.activity.boxId == rhs.activity.boxId
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(activity.boxId)
    }
}

// MARK: - ViewModel

@MainActor
final class PackagingHomeViewModel: ObservableObject {
    @Published var resume: RecentBoxActivity?

    /// Read the resume target from UserDefaults — instant. Hide it after 24
    /// hours of inactivity (probably a finished session).
    func refreshResume() {
        if let activity = RecentActivityService.current(),
           Date().timeIntervalSince(activity.openedAt) < 24 * 60 * 60 {
            resume = activity
        } else {
            resume = nil
        }
    }
}

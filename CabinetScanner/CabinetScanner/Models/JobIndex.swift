import Foundation

// MARK: - Job Index Models
//
// Mirrors the Ops API's /api/job-index and /api/search responses.
//
// Almost every field is optional on purpose. A job's record is assembled from
// whichever feeds have reached it — a CSV export, a webhook, a Sales Order
// lookup — so absence is the normal case, not an error. Views hide what is
// missing rather than showing empty rows.

// MARK: - Provenance

/// Where a record's information came from, and therefore how far to trust it.
enum JobDataSource: String, Codable, CaseIterable {
    /// A ShopVOX response received recently. The only source that may be
    /// presented as a confirmed ShopVOX status.
    case live
    /// Assembled from a Sales Order — order facts, not job facts.
    case derived
    /// From a Jobs-view CSV export. True as at the export, not now.
    case imported
    /// Produced by this app: scanning, packing. Ours, and authoritative.
    case local
    /// Assembled from a manifest with no ShopVOX confirmation at all.
    case inferred

    /// Unknown values decode as `.inferred` — the weakest reading — so a new
    /// server-side source can never be shown as more trustworthy than it is.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = JobDataSource(rawValue: raw) ?? .inferred
    }

    var label: String {
        switch self {
        case .live:     return "Live from ShopVOX"
        case .derived:  return "From Sales Order"
        case .imported: return "From export"
        case .local:    return "Tracked here"
        case .inferred: return "Not confirmed"
        }
    }

    /// Short form for a badge, where the long label will not fit.
    var shortLabel: String {
        switch self {
        case .live:     return "Live"
        case .derived:  return "Order"
        case .imported: return "Export"
        case .local:    return "Ours"
        case .inferred: return "Unconfirmed"
        }
    }
}

// MARK: - Search

struct JobSearchResponse: Decodable {
    let ok: Bool
    let query: String
    let results: [JobSearchResult]
    let customers: [ShopVoxCustomer]?
    let customerLookupFailed: Bool?
    let interpretedAs: QueryInterpretation?
}

/// How the server read the query. Surfaced so a search that returns nothing
/// can explain what it looked for rather than just saying "no results".
struct QueryInterpretation: Decodable {
    let numeric: String?
    let postcode: String?
    let normalised: String?
}

struct JobSearchResult: Decodable, Identifiable, Hashable {
    let id: String
    let jobNumber: String?
    let salesOrderNumber: String?
    let shopifyOrderNumber: String?
    let customerPo: String?
    let customerName: String?
    let customerPostcode: String?
    let jobTitle: String?
    let shipToCity: String?
    let orderDueDate: String?

    let dataSource: JobDataSource
    let isStale: Bool
    let sourceCapturedAt: String?

    /// Which field produced the match, so the row can show why it appeared.
    let matchField: String?
    let matchKind: String?

    static func == (a: JobSearchResult, b: JobSearchResult) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// The strongest reference we can put in front of a person, preferring the
    /// number they are most likely to be holding.
    var primaryReference: String? {
        if let so = salesOrderNumber { return "SO \(so)" }
        if let jb = jobNumber { return "JB \(jb)" }
        if let shopify = shopifyOrderNumber { return "#\(shopify)" }
        return nil
    }

    var displayTitle: String {
        customerName ?? jobTitle ?? primaryReference ?? "Untitled job"
    }
}

struct ShopVoxCustomer: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let email: String?
    let phone: String?
    let city: String?
}

// MARK: - Detail

struct JobDetail: Decodable {
    let ok: Bool
    let id: String
    /// The stable in-app route for this job — the one a QR code will encode.
    let path: String?

    let references: JobReferences
    let customer: JobCustomer
    let dates: JobDates
    let logistics: JobLogistics
    let production: JobProduction

    let instructions: JobInstructions?
    let lineItems: [JobLineItem]?

    /// Which step to put in front of the person.
    ///
    /// Decided by the server rather than here, because ShopVOX's own
    /// `currentStepName` points at an already-completed step on more than half
    /// the jobs in the index — so the app and the website would each have to
    /// work around it, and could disagree.
    let focusStep: FocusStep?

    let team: JobTeam?
    let proof: JobProof?

    let steps: [JobStep]
    let aliases: [JobAlias]
    let provenance: JobProvenance

    let workflowCapabilities: WorkflowCapabilities?

    let shopvoxUrl: String?
    let canOpenInShopvox: Bool
}

/// The written instructions on a job. Every field is null on most jobs in this
/// account, so the view renders nothing at all rather than empty headings.
struct JobInstructions: Decodable {
    let description: String?
    let productionDetails: String?
    let designDetails: String?
    let shippingDetails: String?
    let bomDetails: String?
    let installDetails: String?

    var isEmpty: Bool {
        sections.isEmpty
    }

    /// Populated sections only, in the order they matter on the floor.
    var sections: [(title: String, text: String)] {
        var out: [(String, String)] = []
        if let t = productionDetails { out.append(("Production notes", t)) }
        if let t = shippingDetails { out.append(("Shipping notes", t)) }
        if let t = bomDetails { out.append(("Materials", t)) }
        if let t = designDetails { out.append(("Design notes", t)) }
        if let t = installDetails { out.append(("Install notes", t)) }
        if let t = description { out.append(("Specification", t)) }
        return out
    }
}

struct JobLineItem: Decodable, Identifiable, Hashable {
    let id: String?
    let lineNumber: Int?
    let name: String?
    let description: String?
    let quantity: String?
    let unit: String?
    let workflowState: String?

    /// Identifiable needs something stable even when ShopVOX sent no id.
    var stableId: String { id ?? "\(lineNumber ?? 0)-\(name ?? "item")" }

    var displayName: String { name ?? "Item" }

    var quantityLabel: String? {
        guard let quantity else { return nil }
        if let unit, !unit.isEmpty, unit.lowercased() != "each" {
            return "\(quantity) \(unit)"
        }
        return "× \(quantity)"
    }
}

/// What the app may do to this job's workflow, and what it may not. Sent by
/// the server so a limitation is explained rather than met as an error.
struct WorkflowCapabilities: Decodable {
    let canStartAndComplete: Bool
    let canReopenCompletedStep: Bool
    let canAssign: Bool
    let note: String?
}

struct JobReferences: Decodable {
    let jobNumber: String?
    let salesOrderNumber: String?
    let projectNumber: String?
    let shopifyOrderNumber: String?
    let customerPo: String?
    let shopvoxJobId: String?

    /// Whether this section has anything worth rendering.
    var isEmpty: Bool {
        jobNumber == nil && salesOrderNumber == nil && projectNumber == nil
            && shopifyOrderNumber == nil && customerPo == nil
    }
}

struct JobCustomer: Decodable {
    let name: String?
    let postcode: String?
    let contactName: String?
    let contactEmail: String?

    var isEmpty: Bool {
        name == nil && postcode == nil && contactName == nil && contactEmail == nil
    }
}

struct JobDates: Decodable {
    /// When this job leaves. ShopVOX's `dueDate`, which is the field the
    /// office actually moves and the one despatch alerts watch.
    let despatchDate: String?
    /// Which ShopVOX field that came from, shown so the app never implies a
    /// precision it does not have.
    let despatchDateSource: String?
    /// When the server last confirmed the despatch date against ShopVOX.
    let despatchDateSeenAt: String?

    /// The same value under its older name.
    let orderDueDate: String?
    let productionDueDate: String?

    /// Recorded but deliberately not what alerts fire on — ShopVOX's
    /// `shippingDate` is populated on about half of orders here and nobody
    /// maintains it.
    let shippingDate: String?
    let inHandDate: String?

    var isEmpty: Bool {
        despatchDate == nil && orderDueDate == nil && productionDueDate == nil
            && shippingDate == nil && inHandDate == nil
    }
}

struct JobLogistics: Decodable {
    let shippingMethod: String?
    let shipToCity: String?

    var isEmpty: Bool { shippingMethod == nil && shipToCity == nil }
}

struct JobProduction: Decodable {
    let currentStep: String?
    let currentStepGroup: String?
    let currentStage: String?
    let workflowState: String?
    let daysLeft: Int?
    let priority: Int?

    var isEmpty: Bool {
        currentStep == nil && currentStepGroup == nil && currentStage == nil
            && workflowState == nil && daysLeft == nil
    }
}

/// The server's pick of the step to lead with.
struct FocusStep: Decodable {
    /// ShopVOX's step id, when known. Null for a step reconstructed from a
    /// status change, which can be shown but not moved.
    let id: String?
    let name: String
    let state: String
    /// True when there is nothing left to do on this job at all.
    let isEverythingDone: Bool
}

/// The people ShopVOX has attached to the job.
struct JobTeam: Decodable {
    let salesRep: String?
    let productionManager: String?
    let designer: String?

    var isEmpty: Bool {
        salesRep == nil && productionManager == nil && designer == nil
    }
}

/// ShopVOX exposes a *current* proof and says nothing about approval, so this
/// is never presented as final or approved.
struct JobProof: Decodable {
    /// Whether ShopVOX has a proof on this job at all. About one job in twenty
    /// has none, which is ordinary rather than a fault.
    let available: Bool?
    let label: String?
    /// Path on the Ops server that streams the file behind our credential.
    /// Preferred over `url`: the ShopVOX asset URLs are public and unsigned.
    let path: String?
    let thumbnailPath: String?
    /// The raw ShopVOX address, for opening in a browser where our credential
    /// cannot travel.
    let url: String?
    let thumbnailUrl: String?
    let note: String?

    var isEmpty: Bool { !(available ?? (url != nil)) }
    var displayLabel: String { label ?? "Current proof" }
}

struct JobStep: Decodable, Identifiable, Hashable {
    /// ShopVOX's own id for this step, and what a start/complete is addressed
    /// to. Null for a step reconstructed from a webhook, which carries only a
    /// name — such a step can be shown but not moved.
    let shopvoxStepId: String?
    let name: String
    let group: String?
    let state: String
    let stateLabel: String?
    let observedAt: String?
    let dataSource: JobDataSource
    /// Who worked the step. ShopVOX may list several names on one step.
    let assignedToName: String?
    let estimatedTime: Double?

    let canAct: Bool?
    let actions: [StepActionAvailability]?

    enum CodingKeys: String, CodingKey {
        case shopvoxStepId = "id"
        case name, group, state, stateLabel, observedAt, dataSource
        case assignedToName, estimatedTime, canAct, actions
    }

    /// Identity for SwiftUI. The name is unique per job and is present even
    /// when ShopVOX's id is not.
    var id: String { shopvoxStepId ?? name }

    func action(_ kind: StepActionKind) -> StepActionAvailability? {
        actions?.first { $0.action == kind.rawValue }
    }

    var isActionable: Bool { (canAct ?? false) && shopvoxStepId != nil }

    /// ShopVOX uses several words for "not finished but not running either".
    var isComplete: Bool { state == "completed" }
    var isActive: Bool { state == "started" }
    var isHalted: Bool { state == "paused" || state == "idling" || state == "stopped" }

    var displayState: String {
        // The server sends its own wording so both apps agree; fall back only
        // for a response from an older deploy.
        if let stateLabel { return stateLabel }
        switch state {
        case "completed": return "Done"
        case "started":   return "In progress"
        case "paused":    return "Paused"
        case "idling":    return "Idle"
        case "stopped":   return "Stopped"
        case "ready":     return "Ready"
        case "pending":   return "Not started"
        default:          return state.capitalized
        }
    }
}

enum StepActionKind: String, CaseIterable, Identifiable {
    case start
    case stop
    case complete

    var id: String { rawValue }

    var title: String {
        switch self {
        case .start:    return "Start"
        case .stop:     return "Pause"
        case .complete: return "Complete"
        }
    }

    var systemImage: String {
        switch self {
        case .start:    return "play.fill"
        case .stop:     return "pause.fill"
        case .complete: return "checkmark"
        }
    }
}

/// Whether one action is offered on one step, and the reason when it is not.
/// Rendered on the disabled control so it explains itself.
struct StepActionAvailability: Decodable, Hashable {
    let action: String
    let allowed: Bool
    let reason: String?
}

/// The server's answer to a start/stop/complete.
struct StepActionResponse: Decodable {
    let ok: Bool
    let action: String?
    let stepName: String?
    let previousState: String?
    let state: String?
    /// False when ShopVOX accepted the change but the job could not be
    /// re-read — a different thing from success, and said so.
    let confirmed: Bool?
    let message: String?
    let duplicate: Bool?
    let error: String?
    let reason: String?
    let stateUnchanged: Bool?
}

struct JobAlias: Decodable, Identifiable, Hashable {
    let kind: String
    let value: String
    let confidence: String

    var id: String { "\(kind)|\(value)" }

    var kindLabel: String {
        switch kind {
        case "erp_project_name":      return "Panel label"
        case "manifest_source_name":  return "Manifest"
        case "shopify_order":         return "Shopify"
        case "customer_po":           return "Customer PO"
        case "legacy_job_number":     return "Old job no."
        default:                      return kind.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    /// A guessed link must never look like an established fact.
    var needsConfirmation: Bool { confidence != "confirmed" }
}

struct JobProvenance: Decodable {
    let dataSource: JobDataSource
    let label: String
    let capturedAt: String?
    let isStale: Bool
    let staleSince: String?
    let updatedAt: String?
}

// MARK: - Date views

struct ProductionViewResponse: Decodable {
    let ok: Bool
    let view: String
    let today: String
    let count: Int

    /// What the dates in this response actually mean. Rendered verbatim so a
    /// view can never imply these are confirmed production schedules.
    let dateBasisLabel: String
    let caveat: String

    /// When a period is empty, the next date that does have orders. Computed
    /// server-side so the app never has to guess at the despatch rhythm.
    let nextDue: NextDueDate?

    let jobs: [ProductionJob]
}

struct NextDueDate: Decodable {
    let date: String
    let count: Int
}

struct ProductionJob: Decodable, Identifiable, Hashable {
    let id: String
    let jobNumber: String?
    let salesOrderNumber: String?
    let customerName: String?
    let customerPostcode: String?
    let jobTitle: String?
    let orderDueDate: String?
    let shippingMethod: String?
    let shipToCity: String?
    let currentStep: String?
    let currentStepGroup: String?
    let isOverdue: Bool
    /// Despatch is completed. Absent from servers before 19 Oct 2026.
    let isComplete: Bool?
    let dataSource: JobDataSource
    let isStale: Bool
    /// The job's ShopVOX steps in workflow order, for the row's step bar.
    /// Absent from servers before 19 Oct 2026.
    let steps: [BoardStep]?

    var displayTitle: String { customerName ?? jobTitle ?? "Untitled job" }

    var primaryReference: String? {
        if let so = salesOrderNumber { return "SO \(so)" }
        if let jb = jobNumber { return "JB \(jb)" }
        return nil
    }
}

// MARK: - Courier consignments
//
// A "manual manifest" is the consignment for one job: one customer, one
// courier, a handful of boxes. Raising one from the job page fills in the name
// and links it back, so finishing it can move the job on in ShopVOX.

struct CourierConsignmentInfo: Decodable {
    let ok: Bool
    /// What to put in the name field. Follows the shape the bench has been
    /// typing for 554 consignments — "customer - #shopify" — and is editable.
    let suggestedName: String
    /// The shipping method on the ShopVOX order, as a starting point.
    let suggestedCourier: String?
    let existing: [CourierConsignment]
    /// Present when one is already open for this job. A job can ship in two
    /// parts, so this is a warning rather than a block.
    let openConsignment: CourierConsignment?
    /// False for a record with no ShopVOX job behind it — finishing a
    /// consignment for one cannot move any workflow.
    let canCompleteSteps: Bool
}

struct CourierConsignment: Decodable, Identifiable, Hashable {
    let id: String
    let manifestName: String
    let courier: String?
    let status: String
    let createdAt: String?
    let stepsCompletedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case manifestName = "manifest_name"
        case courier, status
        case createdAt = "created_at"
        case stepsCompletedAt = "steps_completed_at"
    }

    var isOpen: Bool { status == "open" }
    var hasMovedTheJobOn: Bool { stepsCompletedAt != nil }
}

struct CourierConsignmentCreated: Decodable {
    let ok: Bool
    let consignment: CourierConsignment?
    /// Set when this job already had an open consignment — the app says so
    /// rather than silently creating a second.
    let alreadyOpen: CourierConsignment?
    let canCompleteSteps: Bool?
    let error: String?
}

/// The answer to POST …/consignment/:id/started.
/// The jobs a panel's project name belongs to (GET /api/job-index/by-panel).
struct PanelJobsResponse: Decodable {
    let ok: Bool
    let project: String
    let matchedOn: String?
    let jobs: [PanelJob]
}

struct PanelJob: Decodable, Hashable, Identifiable {
    let id: String
    let salesOrderNumber: String?
    let customer: String?
    let title: String?
    let currentStep: String?

    var displayName: String { customer ?? title ?? salesOrderNumber.map { "Sales order \($0)" } ?? "Job" }
}

struct PackingStartedResponse: Decodable {
    let ok: Bool
    /// Whether Pack & Wrap is now running (or already was).
    let started: Bool?
    let message: String?
}

struct CourierConsignmentFinished: Decodable {
    let ok: Bool
    let finished: Bool?
    /// True only when ShopVOX accepted every step.
    let stepsCompleted: Bool?
    /// True when this consignment had already moved the job on. Nothing was
    /// sent again — ShopVOX cannot un-complete a step.
    let alreadyCompleted: Bool?
    let steps: [CourierConsignmentStep]?
    let message: String?
    let error: String?
}

struct CourierConsignmentStep: Decodable, Identifiable, Hashable {
    let ok: Bool
    let stepName: String
    let reason: String
    let message: String
    let state: String?

    var id: String { stepName }
}

// MARK: - Packing a job panel by panel
//
// When the ERP export uploaded at the tooling check carries panel labels, the
// job can be packed against its own parts before it's on a courier manifest:
// the server gives it a packing manifest of its own and moves it, boxes and
// scans, when the office ticks it onto a courier manifest.

/// `GET /api/job-index/:id/packing`.
struct JobPackingStatus: Decodable {
    let ok: Bool
    let available: Bool?
    /// Why it can't be packed panel by panel, when it can't.
    let reason: String?
    /// "ready", "packing" or "on-manifest".
    let state: String?
    /// The courier manifest it's on, once ticked onto one.
    let manifestCode: String?
    let packed: Int?
    let expected: Int?

    var isAvailable: Bool { ok && available == true }
}

/// `POST /api/job-index/:id/packing`. Safe to repeat: it returns the same
/// packing, or the courier manifest the job has since moved to.
struct JobPackingStarted: Decodable {
    let ok: Bool
    let manifestId: String?
    let manifestCode: String?
    let onCourierManifest: Bool?
    let consignment: PackingConsignment?
    let error: String?

    struct PackingConsignment: Decodable {
        let id: String
        let jobIdentifier: String
        let status: String
        let packedCount: Int
        let expectedCount: Int
    }

    /// The consignment as the box screens know it.
    func boxConsignment() -> Consignment? {
        guard let manifestId, let c = consignment else { return nil }
        return Consignment(
            id: c.id,
            manifestId: manifestId,
            jobIdentifier: c.jobIdentifier,
            customerName: c.jobIdentifier,
            expectedItemCount: c.expectedCount,
            packedItemCount: c.packedCount,
            status: c.status == "completed" ? .complete : .open
        )
    }

    /// Where the box screens open, or nil when the server didn't say.
    func panelPacking(courier: String?) -> PanelPacking? {
        guard ok, let consignment = boxConsignment() else { return nil }
        return PanelPacking(
            consignment: consignment,
            manifestId: consignment.manifestId,
            manifestName: manifestCode ?? "",
            courier: courier
        )
    }
}

/// `GET /api/despatch/manifest-jobs`: every job with a labelled ERP export,
/// and where its packing is. The Packing tab lists the ones being packed from
/// the job itself: the server keeps their packing manifests out of the
/// manifest lists, so without this they're only found from the job's page.
struct ManifestJobsResponse: Decodable {
    let ok: Bool
    let jobs: [ManifestJobRow]?
}

struct ManifestJobRow: Decodable, Hashable, Identifiable {
    let jobId: String
    /// "Customer – SO 1234"
    let label: String
    let courier: String?
    /// "ready", "packing" or "on-manifest".
    let state: String
    let packing: PackingCount?

    struct PackingCount: Decodable, Hashable {
        let packed: Int
        let expected: Int
    }

    var id: String { jobId }
}

/// One step of a job on the board: just enough to draw its step bar. The
/// states are the job page's own (pending, ready, started, paused, idling,
/// stopped, completed, unknown).
struct BoardStep: Decodable, Hashable {
    let name: String
    let state: String

    var isComplete: Bool { state == "completed" }
    /// Drawn as an outline, as the job page's track does.
    var isHalted: Bool { state == "paused" || state == "idling" || state == "stopped" }
}

// MARK: - A job's panels, for checking manual consignment scans

/// `GET /api/job-index/:id/panels`: every panel on the job's labelled ERP
/// export (uploaded at the tooling check), and those already in its
/// consignments' boxes. The manual consignment's box screen (APC) reads it
/// once per box and checks each label before saving it: it used to take a
/// panel from any job without a word.
///
/// The rules are the website's `checkScan` (src/lib/despatch/job-panels.ts),
/// which has the tests; keep the two the same.
struct JobPanelList: Decodable {
    let ok: Bool
    let available: Bool?
    /// Why scans can't be checked (no labelled export), when they can't.
    let reason: String?
    /// What the job's labels read, e.g. "Gary Mcshane - 13313".
    let project: String?
    let panels: [Panel]?
    let packed: [PackedPanel]?
    let error: String?

    struct Panel: Decodable {
        let cabinet: String
        let part: String
    }

    struct PackedPanel: Decodable {
        let project: String
        let cabinet: String
        let part: String
        let boxId: String
        let boxNumber: Int
        let consignmentId: String
        let consignmentName: String
    }

    var isAvailable: Bool { ok && available == true && project != nil }

    enum Verdict: Equatable {
        case ok
        case refused(String)
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespaces).lowercased() == b.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// Whether a scanned label belongs in box `boxId`. A repeat within that
    /// box is the screen's own duplicate check, so it isn't refused here.
    func check(_ scan: ScanTriplet, inBox boxId: String) -> Verdict {
        guard isAvailable, let project else { return .ok }
        if !Self.same(scan.projectName, project) {
            return .refused("This panel is for \(scan.projectName), not this job (\(project)).")
        }
        let onJob = (panels ?? []).contains { Self.same($0.cabinet, scan.cabinetName) && Self.same($0.part, scan.partNumber) }
        if !onJob {
            return .refused("\(scan.cabinetName) part \(scan.partNumber) isn't on this job's ERP export.")
        }
        if let packed = (packed ?? []).first(where: {
            $0.boxId != boxId && Self.same($0.project, scan.projectName) && Self.same($0.cabinet, scan.cabinetName) && Self.same($0.part, scan.partNumber)
        }) {
            return .refused("\(scan.cabinetName) part \(scan.partNumber) is already in box \(packed.boxNumber) of \(packed.consignmentName).")
        }
        return .ok
    }
}

// MARK: - What's on the job: its production files

/// `GET /api/job-index/:id/imports`, the parts the job page shows: the ERP
/// export's and 3D model's summaries, the website's figures, and the
/// cabinets on a labelled ERP export. Optional throughout: summaries stored
/// by an older parser lack the newer fields, and the page shows what's there.
struct JobProductionFiles: Decodable {
    let ok: Bool
    let erp: ErpFile?
    let model: ModelFile?
    let figures: Figures?
    let cabinets: [ErpCabinet]?
    let error: String?

    struct ErpFile: Decodable {
        let path: String
        let uploadedAt: String
        let summary: ErpSummary
    }

    struct ErpSummary: Decodable {
        let parts: Int
        let totalAreaM2: Double?
        let packages: [Package]?
        let unknownMaterials: [Unknown]?
        let labelled: Bool?
    }

    struct Package: Decodable {
        /// "mdf" or "signature".
        let group: String
        let areaM2: Double
        let thinAreaM2: Double?
        let parts: Int
        let colours: [Colour]?
    }

    struct Colour: Decodable {
        /// "Sage · 18 mm"
        let colour: String
        let areaM2: Double
    }

    struct Unknown: Decodable {
        let material: String
        let areaM2: Double
        let parts: Int
    }

    struct ModelFile: Decodable {
        let path: String
        let uploadedAt: String
        let summary: ModelSummary
    }

    struct ModelSummary: Decodable {
        let cabinets: [ModelCabinet]
        let panels: Int
        let fronts: Int?
        let warnings: [String]?
    }

    struct ModelCabinet: Decodable {
        let name: String
        let copies: Int
        let panelsEach: Int
    }

    struct Figures: Decodable {
        let panels: Int?
        let areas: [Area]?
        let edges: Int?
        let edgeLengthM: Double?
        let cabinets: Int?
        let cabinetDesigns: Int?
        let fronts: Int?
        let mismatch: Mismatch?
    }

    struct Area: Decodable {
        let group: String
        let areaM2: Double
    }

    struct Mismatch: Decodable {
        let erp: Int
        let model: Int
    }

    /// A cabinet on the labelled ERP export, as its labels print it.
    struct ErpCabinet: Decodable {
        let name: String
        let panels: Int
        let parts: [String]
    }

    var hasAnything: Bool { erp != nil || model != nil }

    /// "MDF" / "Signature", as the website names the two streams.
    static func streamName(_ group: String) -> String {
        group == "signature" ? "Signature" : group == "mdf" ? "MDF" : group.capitalized
    }

    static func m2(_ value: Double) -> String { String(format: "%.1f m²", value) }
}

// MARK: - Packing photos
//
// Photos of a packed consignment, as the ShopVOX app used to take. Stored on
// the job (GET/POST /api/job-index/:id/packing/photos), or on a labelled
// consignment (GET/POST /api/despatch/consignments/:id/photos), which puts
// them on its job too when the job is known. Private: read back with the token.

/// Whose photos: a job's (optionally taken for one of its consignments), or a
/// labelled consignment's.
enum PackingPhotoTarget: Hashable {
    /// `consignment.kind` is "despatch" (labelled) or "manual".
    case job(String, consignment: (kind: String, id: String)?)
    case consignment(String)

    static func == (a: PackingPhotoTarget, b: PackingPhotoTarget) -> Bool { a.key == b.key }
    func hash(into hasher: inout Hasher) { hasher.combine(key) }

    private var key: String {
        switch self {
        case .job(let id, let c): "job:\(id):\(c?.kind ?? ""):\(c?.id ?? "")"
        case .consignment(let id): "consignment:\(id)"
        }
    }
}

struct PackingPhoto: Decodable, Identifiable, Hashable {
    let id: String
    /// Nil for a photo of a courier manifest's consignment whose job isn't linked.
    let jobIndexId: String?
    let contentType: String
    let sizeBytes: Int
    let note: String?
    /// "device:pack-ipad" or "user:lewis".
    let takenBy: String
    let takenAt: String

    var takenByName: String { takenBy.split(separator: ":", maxSplits: 1).last.map(String.init) ?? takenBy }
}

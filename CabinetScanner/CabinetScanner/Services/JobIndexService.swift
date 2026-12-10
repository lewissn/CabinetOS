import Foundation

// MARK: - Job Index Service
//
// Talks to the Ops server's job-index endpoints:
//
//   GET /api/search?q=              universal search
//   GET /api/job-index/:id          full detail for one job
//   GET /api/job-index/views?view=  production date views
//
// These routes require authentication, unlike the older /api/despatch/*
// routes. The device token is sent as a bearer token when one has been set at
// station setup; without it the server answers 401 and the UI says so plainly
// rather than showing an empty list.

enum JobIndexError: LocalizedError {
    /// No token has been saved on this device yet, so there is nothing to send.
    case noTokenOnDevice
    /// The URL could not be built — a configuration fault, not a server one.
    case notConfigured
    /// The server refused the credential. It explains why; that explanation is
    /// carried here verbatim rather than replaced with a guess, because the
    /// two causes — a wrong token, and a server that was never given any —
    /// need completely different people to fix them.
    case unauthorised(serverMessage: String?, reason: String?)
    case notFound
    /// The server answered, but has no such route — it is running a build from
    /// before the job index shipped.
    case notDeployed
    /// As `notDeployed`, for a feature other than job search.
    case missingRoute(String)
    /// The server answered with a sentence fit to show the person as it is.
    case refused(message: String, reason: String?)
    case server(Int)
    case decoding(String)
    case offline
    /// The device is online but the Ops server didn't answer: down, or
    /// unreachable from this network. Not the same fix as no Wi-Fi.
    case unreachable

    var errorDescription: String? {
        switch self {
        case .noTokenOnDevice:
            return "This device has no access token yet. Add it in Settings, then try again."
        case .notConfigured:
            return "This device has not been set up for job search yet."
        case .unauthorised(let serverMessage, _):
            return serverMessage ?? "This device is not authorised. Check its access token in Settings."
        case .notFound:
            return "That job is no longer in the index."
        case .notDeployed:
            return "The server does not have job search yet. It needs the latest deploy."
        case .missingRoute(let feature):
            return "The server does not have \(feature) yet. It needs the latest deploy."
        case .refused(let message, _):
            return message
        case .server(let code):
            return "The server returned an error (\(code))."
        case .decoding(let detail):
            return "The server sent something unexpected. \(detail)"
        case .offline:
            return "This device is offline. This needs Wi-Fi or mobile data."
        case .unreachable:
            return "The Ops server didn't answer. Check the connection, then try again in a minute."
        }
    }

    /// Whether Settings is where this gets fixed, so the UI can offer that
    /// route rather than only a "Try Again" that will fail identically.
    var isAuthProblem: Bool {
        switch self {
        case .noTokenOnDevice, .unauthorised:
            return true
        default:
            return false
        }
    }

    /// True when the fix is on the server, not on this iPad — so the message
    /// can stop telling a packer to check a setting they cannot change.
    var isServerConfigurationProblem: Bool {
        if case .unauthorised(_, let reason) = self {
            return reason == "device_tokens_not_configured"
        }
        return false
    }
}

// MARK: - Device check
//
// The answer to "why will this device not load jobs?", from the server that is
// refusing it. Mirrors GET /api/auth/device-check.

struct DeviceCheckResult: Decodable {
    let authenticated: Bool
    let message: String?
    let reason: String?
    let nextStep: String?
    let identity: Identity?
    let server: ServerState?

    struct Identity: Decodable {
        let kind: String
        let name: String
    }

    struct ServerState: Decodable {
        let authEnforced: Bool
        let deviceTokensConfigured: Int
        let environment: String
    }
}

/// The `{ ok: false, error, reason }` body every Ops route returns on refusal.
private struct APIErrorBody: Decodable {
    let error: String?
    let reason: String?
}

private struct StepActionRequest: Encodable {
    let action: String
    let requestId: String
}

private struct EmptyBody: Encodable {}

private struct CreateConsignmentBody: Encodable {
    let name: String
    let courier: String?
    let note: String?
}

private struct MarkReadRequest: Encodable {
    let ids: [String]?
    let all: Bool?
    let read: Bool?
}

private struct KitPicksRequest: Encodable {
    let items: [Item]

    struct Item: Encodable {
        let key: String
        let picked: Int
    }
}

private struct KitShortageRequest: Encodable {
    let key: String
    let short: Int
    /// Left out of the JSON when nil.
    let note: String?
}

private struct KitPhotoUploaded: Decodable {
    let photo: KitPhoto
}

private struct PackingPhotosList: Decodable {
    let photos: [PackingPhoto]
}

private struct PackingPhotoUploaded: Decodable {
    let photo: PackingPhoto
}

final class JobIndexService {

    private let apiRoot: String
    private let session: URLSession
    private let decoder = JSONDecoder()

    init(apiRoot: String = Configuration.apiRoot) {
        self.apiRoot = apiRoot

        // Search is typed into interactively, so it fails fast rather than
        // queueing: a stale result arriving after three more keystrokes is
        // worse than no result.
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 12
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config)
    }

    // MARK: - Search

    func search(query: String) async throws -> JobSearchResponse {
        var components = URLComponents(string: apiRoot + "/search")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        // A 404 on a search cannot mean "no such job" — it means no such route.
        return try await get(components?.url, missingMeans: .notDeployed)
    }

    // MARK: - Detail

    func jobDetail(id: String) async throws -> JobDetail {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        // Here a 404 genuinely does mean the job is gone.
        return try await get(URL(string: apiRoot + "/job-index/" + encoded), missingMeans: .notFound)
    }

    // MARK: - Production views

    func productionView(_ view: ProductionDateView) async throws -> ProductionViewResponse {
        var components = URLComponents(string: apiRoot + "/job-index/views")
        components?.queryItems = [URLQueryItem(name: "view", value: view.rawValue)]
        // A date view is not a single record, so a 404 is a missing route.
        return try await get(components?.url, missingMeans: .notDeployed)
    }

    // MARK: - Transport

    private func get<T: Decodable>(
        _ url: URL?,
        missingMeans: JobIndexError
    ) async throws -> T {
        guard let url else { throw JobIndexError.notConfigured }

        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        // Fail here rather than at the server: an unauthenticated round trip
        // returns the same 401 as a wrong token and tells nobody anything.
        guard let token = Configuration.deviceAPIToken, !token.isEmpty else {
            throw JobIndexError.noTokenOnDevice
        }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, http) = try await send(request)

        switch http.statusCode {
        case 200...299:
            break
        case 401, 403:
            let body = try? decoder.decode(APIErrorBody.self, from: data)
            throw JobIndexError.unauthorised(serverMessage: body?.error, reason: body?.reason)
        case 404:
            throw missingMeans
        default:
            // A 503 from a migration not run is said in words worth reading.
            if let body = try? decoder.decode(APIErrorBody.self, from: data), let message = body.error {
                throw JobIndexError.refused(message: message, reason: body.reason)
            }
            throw JobIndexError.server(http.statusCode)
        }

        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            #if DEBUG
            let preview = String(data: data.prefix(400), encoding: .utf8) ?? "<binary>"
            print("[JobIndexService] Decode failed for \(url.path): \(error)")
            print("[JobIndexService] Body: \(preview)")
            #endif
            throw JobIndexError.decoding(Self.describeDecoding(error))
        }
    }

    /// "The data couldn't be read because it is missing. (weeks › 2 › days › 1 › colours)":
    /// which field, so a reply the app can't read says where.
    static func describeDecoding(_ error: Error) -> String {
        let context: DecodingError.Context?
        var missingKey: String?
        switch error as? DecodingError {
        case .keyNotFound(let key, let c)?: context = c; missingKey = key.stringValue
        case .valueNotFound(_, let c)?, .typeMismatch(_, let c)?, .dataCorrupted(let c)?: context = c
        default: context = nil
        }
        guard let context else { return error.localizedDescription }
        let path = (context.codingPath.map { $0.intValue.map(String.init) ?? $0.stringValue } + [missingKey].compactMap { $0 })
            .joined(separator: " › ")
        return path.isEmpty ? error.localizedDescription : "\(error.localizedDescription) (\(path))"
    }

    /// One place that turns URLSession's error vocabulary into ours.
    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw JobIndexError.server(-1)
            }
            return (data, http)
        } catch let error as URLError
            where error.code == .notConnectedToInternet
                || error.code == .networkConnectionLost
                || error.code == .dataNotAllowed {
            throw JobIndexError.offline
        } catch let error as URLError
            where error.code == .timedOut
                || error.code == .cannotConnectToHost
                || error.code == .cannotFindHost
                || error.code == .dnsLookupFailed {
            throw JobIndexError.unreachable
        }
    }

    // MARK: - Workflow actions

    /// Start, pause or complete a step, and report what ShopVOX ended up with.
    ///
    /// `requestId` is generated once per tap by the caller and resent on a
    /// retry. It is what stops a double-tap, or a retry after a timeout, from
    /// moving the step twice: the server treats a repeat of the same id as the
    /// same attempt and answers with the original outcome.
    func performStepAction(
        jobId: String,
        stepId: String,
        action: StepActionKind,
        requestId: String
    ) async throws -> StepActionResponse {
        let job = jobId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? jobId
        let step = stepId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? stepId

        guard let url = URL(string: apiRoot + "/job-index/\(job)/steps/\(step)") else {
            throw JobIndexError.notConfigured
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // A workflow write is worth waiting longer for than a search: the
        // server calls ShopVOX and then re-reads the job to confirm.
        request.timeoutInterval = 45
        request.httpBody = try JSONEncoder().encode(
            StepActionRequest(action: action.rawValue, requestId: requestId)
        )

        guard let token = Configuration.deviceAPIToken, !token.isEmpty else {
            throw JobIndexError.noTokenOnDevice
        }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, http) = try await send(request)

        if http.statusCode == 401 || http.statusCode == 403 {
            let body = try? decoder.decode(APIErrorBody.self, from: data)
            throw JobIndexError.unauthorised(serverMessage: body?.error, reason: body?.reason)
        }

        // Every other status still carries a structured body, and its `error`
        // is the whole point — a refusal from ShopVOX must reach the person in
        // ShopVOX's own words rather than as "something went wrong".
        do {
            return try decoder.decode(StepActionResponse.self, from: data)
        } catch {
            throw JobIndexError.server(http.statusCode)
        }
    }

    // MARK: - Proofs

    /// An authenticated request for a job's proof, streamed through Ops.
    ///
    /// Not the ShopVOX URL. Those are public and unsigned, so going through
    /// the Ops server is what keeps customer artwork behind the same sign-in
    /// as the job it belongs to.
    func proofRequest(jobId: String, thumbnail: Bool = false) throws -> URLRequest {
        let job = jobId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? jobId
        var components = URLComponents(string: apiRoot + "/job-index/\(job)/proof")
        if thumbnail { components?.queryItems = [URLQueryItem(name: "thumbnail", value: "1")] }

        guard let url = components?.url else { throw JobIndexError.notConfigured }
        guard let token = Configuration.deviceAPIToken, !token.isEmpty else {
            throw JobIndexError.noTokenOnDevice
        }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 45
        return request
    }

    // MARK: - Courier consignments

    /// What a consignment for this job would be called, and whether one is
    /// already open. Read before showing the form, so the name is filled in
    /// and an existing consignment can be pointed at rather than duplicated.
    /// The packing report, computed by Ops. Ops reads the tables next to the
    /// database, so All Time (every panel scan there has ever been) is one
    /// small response rather than twenty-odd pages downloaded to the phone.
    func reportSummary(period: ReportingPeriod, deviceId: String) async throws -> ReportingSummary {
        var components = URLComponents(string: apiRoot + "/reports/summary")
        components?.queryItems = [
            URLQueryItem(name: "period", value: period.slug),
            URLQueryItem(name: "deviceId", value: deviceId),
        ]
        let response: ReportSummaryResponse = try await get(components?.url, missingMeans: .notDeployed)
        return response.summary
    }

    func consignmentInfo(jobId: String) async throws -> CourierConsignmentInfo {
        let job = jobId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? jobId
        return try await get(
            URL(string: apiRoot + "/job-index/\(job)/consignment"),
            missingMeans: .notFound
        )
    }

    func createConsignment(
        jobId: String,
        name: String,
        courier: String?,
        note: String?
    ) async throws -> CourierConsignmentCreated {
        let job = jobId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? jobId
        guard let url = URL(string: apiRoot + "/job-index/\(job)/consignment") else {
            throw JobIndexError.notConfigured
        }
        return try await post(url, body: CreateConsignmentBody(name: name, courier: courier, note: note))
    }

    /// Finish a consignment, completing the job's packing steps in ShopVOX.
    ///
    /// Goes through Ops rather than writing to Supabase directly, because the
    /// ShopVOX credentials live on the server and the two completions have to
    /// be recorded and de-duplicated somewhere a second tap cannot reach.
    func finishConsignment(jobId: String, manifestId: String) async throws -> CourierConsignmentFinished {
        let job = jobId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? jobId
        let manifest = manifestId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? manifestId
        guard let url = URL(string: apiRoot + "/job-index/\(job)/consignment/\(manifest)/finish") else {
            throw JobIndexError.notConfigured
        }
        // Two ShopVOX writes, each followed by a re-read.
        return try await post(url, body: EmptyBody(), timeout: 90)
    }

    /// Packing has begun on a manual consignment: start the job's Pack & Wrap
    /// step in ShopVOX. Safe to repeat; a step already running is left alone.
    /// A labelled consignment needs no call: its first scan does this on the
    /// server.
    func packingStarted(jobId: String, manifestId: String) async throws -> PackingStartedResponse {
        if Configuration.isMock { return PackingStartedResponse(ok: true, started: true, message: nil) }
        let manifest = manifestId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? manifestId
        guard let url = URL(string: apiRoot + "/job-index/\(escaped(jobId))/consignment/\(manifest)/started") else {
            throw JobIndexError.notConfigured
        }
        return try await post(url, body: EmptyBody(), timeout: 60)
    }

    // MARK: - Packing a job panel by panel

    /// Whether the job can be packed against its own panel labels, and where
    /// that packing is: ready, packing, or on a courier manifest already.
    func packingStatus(jobId: String) async throws -> JobPackingStatus {
        if Configuration.isMock {
            return JobPackingStatus(ok: true, available: true, reason: nil, state: "packing",
                                    manifestCode: nil, packed: 0, expected: 24)
        }
        return try await get(URL(string: apiRoot + "/job-index/\(escaped(jobId))/packing"),
                             missingMeans: .missingRoute("packing a job from its page"))
    }

    /// Start, or carry on with, the job's packing. Returns the manifest and
    /// consignment the box screens scan against. Read it again each time the
    /// job is opened: the packing manifest goes once the job moves to a
    /// courier manifest.
    func startPacking(jobId: String) async throws -> JobPackingStarted {
        if Configuration.isMock {
            // The mock despatch service's first consignment, so the box
            // screens have something to show and nothing is written live.
            return JobPackingStarted(
                ok: true, manifestId: "manifest-001", manifestCode: "M-MOCK-J", onCourierManifest: false,
                consignment: .init(id: "cons-001", jobIdentifier: "Lewis Nichols - 29248",
                                   status: "scanning", packedCount: 0, expectedCount: 24),
                error: nil
            )
        }
        guard let url = URL(string: apiRoot + "/job-index/\(escaped(jobId))/packing") else {
            throw JobIndexError.notConfigured
        }
        return try await post(url, body: EmptyBody())
    }

    /// Jobs being packed from their own page and not on a courier manifest
    /// yet, for the Packing tab. Open one with `startPacking(jobId:)`.
    func jobsBeingPacked() async throws -> [ManifestJobRow] {
        if Configuration.isMock {
            return [ManifestJobRow(jobId: "job-001", label: "Lewis Nichols – SO 29248", courier: "BJS",
                                   state: "packing", packing: .init(packed: 6, expected: 24))]
        }
        let response: ManifestJobsResponse = try await get(
            URL(string: apiRoot + "/despatch/manifest-jobs"),
            missingMeans: .missingRoute("packing a job from its page")
        )
        return (response.jobs ?? []).filter { $0.state == "packing" }
    }

    /// The job's panels and those already packed, for checking scans in a
    /// manual consignment's box. See `JobPanelList`.
    func jobPanels(jobId: String) async throws -> JobPanelList {
        if Configuration.isMock {
            return JobPanelList(ok: true, available: false, reason: "Scans aren't checked in the demo.",
                                project: nil, panels: nil, packed: nil, error: nil)
        }
        return try await get(URL(string: apiRoot + "/job-index/\(escaped(jobId))/panels"),
                             missingMeans: .missingRoute("checking scans against the job"))
    }

    /// What's on the job, from its production files (ERP export, 3D model).
    func productionFiles(jobId: String) async throws -> JobProductionFiles {
        if Configuration.isMock {
            let json = """
            {"ok":true,"erp":{"path":"SO 10734.csv","uploadedAt":"2026-11-20T10:00:00Z","summary":{"parts":26,"totalAreaM2":9.4,
             "packages":[{"group":"mdf","areaM2":6.1,"thinAreaM2":1.2,"parts":18,"colours":[{"colour":"Paintable MDF · 18 mm","areaM2":6.1}]},
             {"group":"signature","areaM2":2.1,"thinAreaM2":0,"parts":8,"colours":[{"colour":"Sage · 18 mm","areaM2":2.1}]}],"labelled":true}},
             "model":null,"figures":{"panels":26,"areas":[{"group":"mdf","areaM2":6.1},{"group":"signature","areaM2":2.1}],
             "edges":104,"edgeLengthM":88.2,"cabinets":null,"cabinetDesigns":null,"fronts":null,"mismatch":null},
             "cabinets":[{"name":"DMC","panels":6,"parts":["Top","Base","Left side","Right side","Back","Shelf"]},
             {"name":"LDC","panels":8,"parts":["Top","Base","Left side","Right side","Back","Shelf","Door 1","Door 2"]}]}
            """
            return try decoder.decode(JobProductionFiles.self, from: Data(json.utf8))
        }
        return try await get(URL(string: apiRoot + "/job-index/\(escaped(jobId))/imports"),
                             missingMeans: .missingRoute("the job's production files"))
    }

    // MARK: - Fitting kit

    func fittingKit(jobId: String) async throws -> FittingKitResponse {
        if Configuration.isMock { return try await MockKitStore.shared.kit(jobId: jobId) }
        return try await get(URL(string: apiRoot + "/job-index/\(escaped(jobId))/kit"),
                      missingMeans: .missingRoute("fitting kits"))
    }

    /// Absolute counts, never "+1", so sending a batch twice changes nothing.
    ///
    /// A refusal about the batch comes back as a response, for the queue to
    /// act on. Anything that says nothing about the batch (no connection, the
    /// server down) throws, and the queue holds on to it.
    func savePicks(jobId: String, picks: [String: Int]) async throws -> KitPicksResponse {
        if Configuration.isMock { return try await MockKitStore.shared.savePicks(jobId: jobId, picks: picks) }
        guard let url = URL(string: apiRoot + "/job-index/\(escaped(jobId))/kit/picks") else {
            throw JobIndexError.notConfigured
        }
        var request = try authorisedRequest(url, method: "PUT", timeout: 20)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(
            KitPicksRequest(items: picks.map { KitPicksRequest.Item(key: $0.key, picked: $0.value) })
        )

        let (data, http) = try await send(request)
        try throwIfNoAccessOrDown(http, data: data)
        do {
            return try decoder.decode(KitPicksResponse.self, from: data)
        } catch {
            throw JobIndexError.server(http.statusCode)
        }
    }

    /// "Not enough of this on the shelf." Reporting the same item again updates
    /// its open shortage, so a retry is safe.
    ///
    /// A refusal (`not_on_kit`, `no_kit`, `bad_shortage`) comes back as a
    /// response; no connection, no access or the server down (including
    /// `not_set_up`, a 503) throws.
    func reportShortage(jobId: String, key: String, short: Int, note: String?) async throws -> KitShortageResponse {
        if Configuration.isMock {
            return await MockKitStore.shared.reportShortage(jobId: jobId, key: key, short: short, note: note)
        }
        guard let url = URL(string: apiRoot + "/job-index/\(escaped(jobId))/kit/shortages") else {
            throw JobIndexError.notConfigured
        }
        var request = try authorisedRequest(url, method: "POST", timeout: 20)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(KitShortageRequest(key: key, short: short, note: note))

        let (data, http) = try await send(request)
        return try shortageResponse(http, data: data)
    }

    /// Take a shortage back. A 404 `not_open` means it had already closed,
    /// which also comes back as a response.
    func clearShortage(jobId: String, shortageId: String) async throws -> KitShortageResponse {
        if Configuration.isMock {
            return await MockKitStore.shared.clearShortage(jobId: jobId, shortageId: shortageId)
        }
        guard let url = URL(string: apiRoot + "/job-index/\(escaped(jobId))/kit/shortages/\(escaped(shortageId))") else {
            throw JobIndexError.notConfigured
        }
        var request = try authorisedRequest(url, method: "DELETE", timeout: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, http) = try await send(request)
        return try shortageResponse(http, data: data)
    }

    private func shortageResponse(_ http: HTTPURLResponse, data: Data) throws -> KitShortageResponse {
        try throwIfNoAccessOrDown(http, data: data)
        do {
            return try decoder.decode(KitShortageResponse.self, from: data)
        } catch {
            // No JSON at all on a 404: a server from before shortages.
            if http.statusCode == 404 { throw JobIndexError.missingRoute("kit shortages") }
            throw JobIndexError.server(http.statusCode)
        }
    }

    func uploadKitPhoto(jobId: String, jpeg: Data) async throws -> KitPhoto {
        guard let url = URL(string: apiRoot + "/job-index/\(escaped(jobId))/kit/photos") else {
            throw JobIndexError.notConfigured
        }
        let boundary = "CabinetOS-\(UUID().uuidString)"
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"kit.jpg\"\r\n".utf8))
        body.append(Data("Content-Type: image/jpeg\r\n\r\n".utf8))
        body.append(jpeg)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = try authorisedRequest(url, method: "POST", timeout: 60)
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body

        let (data, http) = try await send(request)
        try throwIfNoAccessOrDown(http, data: data)
        guard (200...299).contains(http.statusCode) else {
            let error = try? decoder.decode(APIErrorBody.self, from: data)
            throw JobIndexError.refused(message: error?.error ?? "The photo wasn't accepted.", reason: error?.reason)
        }
        do {
            return try decoder.decode(KitPhotoUploaded.self, from: data).photo
        } catch {
            throw JobIndexError.decoding(Self.describeDecoding(error))
        }
    }

    /// Photos are private: there's no public link, so they're fetched with the
    /// device's token. Built from the ids rather than the `url` in the response,
    /// so the token can only ever go to this server.
    func kitPhotoData(jobId: String, photoId: String) async throws -> Data {
        guard let url = URL(string: apiRoot + "/job-index/\(escaped(jobId))/kit/photos/\(escaped(photoId))") else {
            throw JobIndexError.notConfigured
        }
        let (data, http) = try await send(try authorisedRequest(url, method: "GET", timeout: 30))
        try throwIfNoAccessOrDown(http, data: data)
        guard (200...299).contains(http.statusCode) else { throw JobIndexError.server(http.statusCode) }
        return data
    }

    func deleteKitPhoto(jobId: String, photoId: String) async throws {
        guard let url = URL(string: apiRoot + "/job-index/\(escaped(jobId))/kit/photos/\(escaped(photoId))") else {
            throw JobIndexError.notConfigured
        }
        let (data, http) = try await send(try authorisedRequest(url, method: "DELETE", timeout: 20))
        try throwIfNoAccessOrDown(http, data: data)
        // A 404 means it has already gone, which is what was asked for.
        guard (200...299).contains(http.statusCode) || http.statusCode == 404 else {
            throw JobIndexError.server(http.statusCode)
        }
    }

    // MARK: - Packing photos

    /// Where a target's photos live on the server.
    private func packingPhotosPath(_ target: PackingPhotoTarget) -> String {
        switch target {
        case .job(let jobId, _): return apiRoot + "/job-index/\(escaped(jobId))/packing/photos"
        case .consignment(let id): return apiRoot + "/despatch/consignments/\(escaped(id))/photos"
        }
    }

    func packingPhotos(_ target: PackingPhotoTarget) async throws -> [PackingPhoto] {
        if Configuration.isMock { return [] }
        let list: PackingPhotosList = try await get(URL(string: packingPhotosPath(target)),
                                                    missingMeans: .missingRoute("packing photos"))
        return list.photos
    }

    func uploadPackingPhoto(_ target: PackingPhotoTarget, jpeg: Data) async throws -> PackingPhoto {
        guard let url = URL(string: packingPhotosPath(target)) else { throw JobIndexError.notConfigured }
        let boundary = "CabinetOS-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        if case .job(_, let consignment?) = target {
            field("consignmentKind", consignment.kind)
            field("consignmentId", consignment.id)
        }
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"packing.jpg\"\r\n".utf8))
        body.append(Data("Content-Type: image/jpeg\r\n\r\n".utf8))
        body.append(jpeg)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = try authorisedRequest(url, method: "POST", timeout: 60)
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body

        let (data, http) = try await send(request)
        try throwIfNoAccessOrDown(http, data: data)
        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 404, (try? decoder.decode(APIErrorBody.self, from: data)) == nil {
                throw JobIndexError.missingRoute("packing photos")
            }
            let error = try? decoder.decode(APIErrorBody.self, from: data)
            throw JobIndexError.refused(message: error?.error ?? "The photo wasn't accepted.", reason: error?.reason)
        }
        do {
            return try decoder.decode(PackingPhotoUploaded.self, from: data).photo
        } catch {
            throw JobIndexError.decoding(Self.describeDecoding(error))
        }
    }

    /// Private like kit photos: fetched with the token, from a path built from
    /// the ids (never the response's `url`), so the token only goes here.
    func packingPhotoData(_ target: PackingPhotoTarget, photo: PackingPhoto) async throws -> Data {
        let path = photo.jobIndexId.map { apiRoot + "/job-index/\(escaped($0))/packing/photos" } ?? packingPhotosPath(target)
        guard let url = URL(string: path + "/\(escaped(photo.id))") else { throw JobIndexError.notConfigured }
        let (data, http) = try await send(try authorisedRequest(url, method: "GET", timeout: 30))
        try throwIfNoAccessOrDown(http, data: data)
        guard (200...299).contains(http.statusCode) else { throw JobIndexError.server(http.statusCode) }
        return data
    }

    func deletePackingPhoto(_ target: PackingPhotoTarget, photo: PackingPhoto) async throws {
        let path = photo.jobIndexId.map { apiRoot + "/job-index/\(escaped($0))/packing/photos" } ?? packingPhotosPath(target)
        guard let url = URL(string: path + "/\(escaped(photo.id))") else { throw JobIndexError.notConfigured }
        let (data, http) = try await send(try authorisedRequest(url, method: "DELETE", timeout: 20))
        try throwIfNoAccessOrDown(http, data: data)
        // A 404 means it has already gone, which is what was asked for.
        guard (200...299).contains(http.statusCode) || http.statusCode == 404 else {
            throw JobIndexError.server(http.statusCode)
        }
    }

    // MARK: - Stations

    func stations() async throws -> [Station] {
        if Configuration.isMock { return try await MockKitStore.shared.stations() }
        let response: StationsResponse = try await get(URL(string: apiRoot + "/stations"),
                                                       missingMeans: .missingRoute("workshop stations"))
        return response.stations
    }

    func stationQueue(id: String) async throws -> StationQueue {
        if Configuration.isMock { return try await MockKitStore.shared.stationQueue(id: id) }
        return try await get(URL(string: apiRoot + "/stations/\(escaped(id))"),
                      missingMeans: .missingRoute("workshop stations"))
    }

    // MARK: - Production board

    func productionBoard() async throws -> ProductionBoardResponse {
        try await get(URL(string: apiRoot + "/board"), missingMeans: .missingRoute("the production board"))
    }

    // MARK: - Shared by the calls above

    private func escaped(_ component: String) -> String {
        component.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? component
    }

    private func authorisedRequest(_ url: URL, method: String, timeout: TimeInterval) throws -> URLRequest {
        guard let token = Configuration.deviceAPIToken, !token.isEmpty else {
            throw JobIndexError.noTokenOnDevice
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func throwIfNoAccessOrDown(_ http: HTTPURLResponse, data: Data) throws {
        let error = try? decoder.decode(APIErrorBody.self, from: data)
        if http.statusCode == 401 || http.statusCode == 403 {
            throw JobIndexError.unauthorised(serverMessage: error?.error, reason: error?.reason)
        }
        if http.statusCode >= 500 {
            if let message = error?.error { throw JobIndexError.refused(message: message, reason: error?.reason) }
            throw JobIndexError.server(http.statusCode)
        }
    }

    // MARK: - Notifications

    func notifications(since: String? = nil, limit: Int = 50) async throws -> NotificationFeed {
        var components = URLComponents(string: apiRoot + "/notifications")
        var items = [URLQueryItem(name: "limit", value: String(limit))]
        if let since { items.append(URLQueryItem(name: "since", value: since)) }
        components?.queryItems = items
        return try await get(components?.url, missingMeans: .notDeployed)
    }

    /// Mark specific notifications read, or everything this device can see.
    @discardableResult
    func markNotifications(ids: [String] = [], all: Bool = false, read: Bool = true) async throws -> Bool {
        guard let url = URL(string: apiRoot + "/notifications/read") else {
            throw JobIndexError.notConfigured
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(
            MarkReadRequest(ids: ids.isEmpty ? nil : ids, all: all ? true : nil, read: read ? nil : false)
        )

        guard let token = Configuration.deviceAPIToken, !token.isEmpty else {
            throw JobIndexError.noTokenOnDevice
        }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (_, http) = try await send(request)
        return (200...299).contains(http.statusCode)
    }

    // MARK: - POST transport

    private func post<Body: Encodable, T: Decodable>(
        _ url: URL,
        body: Body,
        timeout: TimeInterval = 45
    ) async throws -> T {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = timeout
        request.httpBody = try JSONEncoder().encode(body)

        guard let token = Configuration.deviceAPIToken, !token.isEmpty else {
            throw JobIndexError.noTokenOnDevice
        }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let (data, http) = try await send(request)

        if http.statusCode == 401 || http.statusCode == 403 {
            let error = try? decoder.decode(APIErrorBody.self, from: data)
            throw JobIndexError.unauthorised(serverMessage: error?.error, reason: error?.reason)
        }

        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            // A structured refusal is still worth surfacing in the server's
            // own words rather than as a decode failure.
            if let error = try? decoder.decode(APIErrorBody.self, from: data), let message = error.error {
                throw JobIndexError.decoding(message)
            }
            throw JobIndexError.server(http.statusCode)
        }
    }

    // MARK: - Device check
    //
    // Deliberately sends whatever token is saved — including none — and reads
    // the diagnosis out of a 200. The endpoint never refuses, because a 401
    // here would be the same dead end it exists to explain.

    func deviceCheck() async throws -> DeviceCheckResult {
        guard let url = URL(string: apiRoot + "/auth/device-check") else {
            throw JobIndexError.notConfigured
        }

        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = Configuration.deviceAPIToken, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let (data, http) = try await send(request)

        // An older deploy has no such route. Say that, rather than reporting a
        // decode failure for a 404 page.
        guard http.statusCode != 404 else { throw JobIndexError.notDeployed }
        guard (200...299).contains(http.statusCode) else {
            throw JobIndexError.server(http.statusCode)
        }

        do {
            return try decoder.decode(DeviceCheckResult.self, from: data)
        } catch {
            throw JobIndexError.decoding(Self.describeDecoding(error))
        }
    }
}

// MARK: - Date views

/// Ordered the way the workshop uses them: what is late, what is imminent,
/// then the wider picture.
///
/// Week views lead because due dates here land almost entirely on Tuesdays and
/// Fridays — a single-day view shows nothing on a Thursday however complete
/// the index is, so it is a poor thing to open on.
enum ProductionDateView: String, CaseIterable, Identifiable {
    case overdue
    case thisWeek = "this-week"
    case today
    case tomorrow
    case nextWeek = "next-week"
    case upcoming
    case yesterday
    case recentlyCompleted = "recently-completed"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overdue:           return "Overdue"
        case .thisWeek:          return "This Week"
        case .today:             return "Today"
        case .tomorrow:          return "Tomorrow"
        case .nextWeek:          return "Next Week"
        case .upcoming:          return "Upcoming"
        case .yesterday:         return "Yesterday"
        case .recentlyCompleted: return "Recent"
        }
    }

    var systemImage: String {
        switch self {
        case .overdue:           return "exclamationmark.triangle"
        case .thisWeek:          return "calendar"
        case .today:             return "sun.max"
        case .tomorrow:          return "arrow.uturn.forward"
        case .nextWeek:          return "calendar.badge.plus"
        case .upcoming:          return "calendar.badge.clock"
        case .yesterday:         return "arrow.uturn.backward"
        case .recentlyCompleted: return "checkmark.circle"
        }
    }
}

// MARK: - Report summary

private struct ReportSummaryResponse: Decodable {
    let ok: Bool
    let summary: ReportingSummary
}

extension ReportingPeriod {
    /// The name Ops uses for the period.
    var slug: String {
        switch self {
        case .today: "today"
        case .thisWeek: "this-week"
        case .thisMonth: "this-month"
        case .allTime: "all-time"
        }
    }
}

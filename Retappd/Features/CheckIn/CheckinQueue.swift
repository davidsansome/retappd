import Foundation
import Observation
import UIKit
import UserNotifications

// MARK: - Models

struct NewCheckinDraft: Codable, Equatable, Sendable {
    var beerBid: Int
    var foursquareId: String?
    var lat: Double?
    var lng: Double?
    var rating: Double
    var shout: String
    var containerId: Int?
    var taggedUserIds: [Int]
    var purchaseFoursquareId: String?
    var flavorIds: [Int]
    var venue: Venue? = nil
}

struct EditCheckinDraft: Codable, Equatable {
    var checkinId: Int
    var beerBid: Int?
    var venueFoursquareId: String?
    var venueLat: Double?
    var venueLng: Double?
    var venue: Venue?
    var rating: Double
    var shout: String
    var containerId: Int?
    var servingTypeName: String?
    var taggedUserIds: [Int]
    var flavorIds: [Int]
    var purchaseFoursquareId: String?
    var shop: Venue?

    init(
        checkinId: Int,
        beerBid: Int?,
        venueFoursquareId: String?,
        venueLat: Double?,
        venueLng: Double?,
        venue: Venue? = nil,
        rating: Double,
        shout: String,
        containerId: Int?,
        servingTypeName: String?,
        taggedUserIds: [Int] = [],
        flavorIds: [Int] = [],
        purchaseFoursquareId: String?,
        shop: Venue?
    ) {
        self.checkinId = checkinId
        self.beerBid = beerBid
        self.venueFoursquareId = venueFoursquareId
        self.venueLat = venueLat
        self.venueLng = venueLng
        self.venue = venue
        self.rating = rating
        self.shout = shout
        self.containerId = containerId
        self.servingTypeName = servingTypeName
        self.taggedUserIds = taggedUserIds
        self.flavorIds = flavorIds
        self.purchaseFoursquareId = purchaseFoursquareId
        self.shop = shop
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        checkinId = try c.decode(Int.self, forKey: .checkinId)
        beerBid = try c.decodeIfPresent(Int.self, forKey: .beerBid)
        venueFoursquareId = try c.decodeIfPresent(String.self, forKey: .venueFoursquareId)
        venueLat = try c.decodeIfPresent(Double.self, forKey: .venueLat)
        venueLng = try c.decodeIfPresent(Double.self, forKey: .venueLng)
        venue = try c.decodeIfPresent(Venue.self, forKey: .venue)
        rating = try c.decode(Double.self, forKey: .rating)
        shout = try c.decode(String.self, forKey: .shout)
        containerId = try c.decodeIfPresent(Int.self, forKey: .containerId)
        servingTypeName = try c.decodeIfPresent(String.self, forKey: .servingTypeName)
        taggedUserIds = try c.decodeIfPresent([Int].self, forKey: .taggedUserIds) ?? []
        flavorIds = try c.decodeIfPresent([Int].self, forKey: .flavorIds) ?? []
        purchaseFoursquareId = try c.decodeIfPresent(String.self, forKey: .purchaseFoursquareId)
        shop = try c.decodeIfPresent(Venue.self, forKey: .shop)
    }
}

struct QueuedCheckin: Codable, Identifiable, Equatable {
    enum Kind: Codable, Equatable {
        case new(NewCheckinDraft)
        case edit(EditCheckinDraft)
    }

    enum FailedStep: Codable, Equatable {
        case checkin
        case photoUpload(checkinId: Int, uploadURL: URL, destinationURL: URL)
        case photoComplete(checkinId: Int, destinationURL: URL)
    }

    enum Phase: Codable, Equatable {
        case preparing
        case submittingCheckin
        case uploadingPhoto(checkinId: Int, uploadURL: URL, destinationURL: URL)
        case completingPhoto(checkinId: Int, destinationURL: URL)
        case failed(step: FailedStep, message: String)
    }

    var id: UUID
    var username: String
    var createdAt: Date
    var beerBid: Int
    var beerName: String
    var breweryName: String
    var hasPhoto: Bool
    var kind: Kind
    var phase: Phase

    var isFailed: Bool {
        if case .failed = phase { return true }
        return false
    }

    /// True once Step 1 has succeeded on Untappd and only the photo upload/completion remains.
    var checkinAlreadySaved: Bool {
        switch phase {
        case .uploadingPhoto, .completingPhoto:
            return true
        case .failed(let step, _):
            switch step {
            case .checkin: return false
            case .photoUpload, .photoComplete: return true
            }
        case .preparing, .submittingCheckin:
            return false
        }
    }

    var isEdit: Bool {
        if case .edit = kind { return true }
        return false
    }

    var activeStatusText: String {
        switch phase {
        case .uploadingPhoto, .completingPhoto:
            "Uploading photo for \(beerName)…"
        case .preparing, .submittingCheckin, .failed:
            isEdit ? "Saving \(beerName)…" : "Checking in \(beerName)…"
        }
    }
}

struct CheckinCompletedToast: Identifiable, Equatable {
    let id = UUID()
    let message: String
}

enum CheckinStepTag: String {
    case step1
    case step2
    case step2refresh
    case step3
}

// MARK: - Transport & Background Task Abstractions

struct ActiveBackgroundTask: Equatable, Sendable {
    var taskDescription: String?
}

@MainActor
protocol CheckinBackgroundTransportDelegate: AnyObject {
    func transportDidComplete(
        taskDescription: String?,
        response: HTTPURLResponse?,
        data: Data,
        error: Error?
    )
    func transportDidFinishBackgroundEvents()
}

protocol CheckinBackgroundTransport: AnyObject {
    var delegate: CheckinBackgroundTransportDelegate? { get set }
    func startUpload(request: URLRequest, fromFile fileURL: URL, taskDescription: String)
    func activeTasks() async -> [ActiveBackgroundTask]
    func cancelTasks(matching jobID: UUID) async
    func cancelAllTasks() async
}

protocol BackgroundTaskBeginner {
    @MainActor
    func beginBackgroundTask(name: String, expirationHandler: @escaping () -> Void) -> UIBackgroundTaskIdentifier
    @MainActor
    func endBackgroundTask(_ identifier: UIBackgroundTaskIdentifier)
}

struct SystemBackgroundTaskBeginner: BackgroundTaskBeginner {
    @MainActor
    func beginBackgroundTask(name: String, expirationHandler: @escaping () -> Void) -> UIBackgroundTaskIdentifier {
        UIApplication.shared.beginBackgroundTask(withName: name, expirationHandler: expirationHandler)
    }

    @MainActor
    func endBackgroundTask(_ identifier: UIBackgroundTaskIdentifier) {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
    }
}

// MARK: - Production Background URLSession Transport

/// Wraps a background `URLSession` so check-in POSTs and S3 photo PUTs continue out-of-process
/// even if the user locks their phone or the OS suspends/terminates Retappd.
final class BackgroundURLSessionTransport: NSObject, CheckinBackgroundTransport, URLSessionDataDelegate, @unchecked Sendable {
    static let sessionIdentifier = "com.davidsansome.retappd.checkin-upload"
    static let resourceTimeout: TimeInterval = 15 * 60

    weak var delegate: CheckinBackgroundTransportDelegate?

    private let delegateQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.davidsansome.retappd.checkin-upload.delegate"
        q.maxConcurrentOperationCount = 1
        return q
    }()

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = Self.resourceTimeout
        return URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
    }()

    /// Accessed exclusively on `delegateQueue`.
    private var responseBuffers: [Int: Data] = [:]

    func ensureSessionStarted() {
        _ = session
    }

    func startUpload(request: URLRequest, fromFile fileURL: URL, taskDescription: String) {
        var req = request
        // Background URLSession requires httpBody to be nil when uploading from a file.
        req.httpBody = nil
        let task = session.uploadTask(with: req, fromFile: fileURL)
        task.taskDescription = taskDescription
        task.resume()
    }

    func activeTasks() async -> [ActiveBackgroundTask] {
        let tasks = await session.allTasks
        return tasks.filter { $0.state == .running || $0.state == .suspended }
            .map { ActiveBackgroundTask(taskDescription: $0.taskDescription) }
    }

    func cancelTasks(matching jobID: UUID) async {
        let prefix = "\(jobID.uuidString)|"
        let tasks = await session.allTasks
        for task in tasks where task.taskDescription?.hasPrefix(prefix) == true {
            task.cancel()
        }
    }

    func cancelAllTasks() async {
        let tasks = await session.allTasks
        for task in tasks { task.cancel() }
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        responseBuffers[dataTask.taskIdentifier, default: Data()].append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let data = responseBuffers.removeValue(forKey: task.taskIdentifier) ?? Data()
        let description = task.taskDescription
        let httpResponse = task.response as? HTTPURLResponse
        // Dispatch via main queue (FIFO) so chained next-step tasks are created and resumed
        // strictly before `urlSessionDidFinishEvents` invokes the system completion handler.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.delegate?.transportDidComplete(
                    taskDescription: description,
                    response: httpResponse,
                    data: data,
                    error: error
                )
            }
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.delegate?.transportDidFinishBackgroundEvents()
            }
        }
    }
}

// MARK: - Request Builder Helper

extension APIRequest {
    static func editCheckin(draft: EditCheckinDraft, isPhoto: Bool) -> APIRequest {
        editCheckin(
            checkinId: draft.checkinId,
            beerBid: draft.beerBid,
            venueFoursquareId: draft.venueFoursquareId,
            venueLat: draft.venueLat,
            venueLng: draft.venueLng,
            rating: draft.rating,
            shout: draft.shout,
            containerId: draft.containerId,
            taggedUserIds: draft.taggedUserIds,
            flavorIds: draft.flavorIds,
            purchaseFoursquareId: draft.purchaseFoursquareId,
            isPhoto: isPhoto
        )
    }
}

// MARK: - CheckinQueue

/// Durable background outbox for check-ins and photo uploads.
///
/// Persists pending jobs and upload files under `Application Support/PendingCheckins/` with
/// `completeUntilFirstUserAuthentication` protection and drives all network steps through a
/// background `URLSession` so check-ins finish even when the user immediately locks their phone.
@Observable @MainActor
final class CheckinQueue: CheckinBackgroundTransportDelegate {
    static let shared = CheckinQueue()

    private(set) var jobs: [QueuedCheckin] = []
    private(set) var completedToast: CheckinCompletedToast?

    @ObservationIgnored private let transport: CheckinBackgroundTransport
    @ObservationIgnored private let storageDirectory: URL
    @ObservationIgnored private let backgroundTasks: BackgroundTaskBeginner
    @ObservationIgnored private let imageEncoder: @Sendable (UIImage) async -> Data?
    @ObservationIgnored private let tokenProvider: () -> String?
    @ObservationIgnored private let onUnauthorized: () -> Void
    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored private let isAppActive: () -> Bool
    @ObservationIgnored private let notificationAuthStatus: () async -> UNAuthorizationStatus
    @ObservationIgnored private let scheduleFailureNotification: (UUID, String) -> Void
    @ObservationIgnored private let onSuccessHaptic: () -> Void
    @ObservationIgnored private let onCheckinSaved: @MainActor (Int, String, String, Venue?, Int?) -> Void
    @ObservationIgnored private let toastDuration: Duration

    @ObservationIgnored private var started = false
    @ObservationIgnored private var backgroundCompletionHandler: (() -> Void)?
    @ObservationIgnored private var backgroundEventsFinished = false
    @ObservationIgnored private var pendingBackgroundWorkCount = 0
    @ObservationIgnored private var toastClearTask: Task<Void, Never>?
    private struct EditingContext {
        var original: Checkin
        var taggedFriends: [User]
        var flavorTags: [FlavorTag]
    }

    /// Original `Checkin` objects and rich edited values kept in memory for in-session edits so
    /// `.checkinEdited` can update feeds and detail views in place without losing unedited fields.
    @ObservationIgnored private var editingCheckins: [UUID: EditingContext] = [:]
    /// Tracks jobs that have already refreshed an expired S3 presigned URL once to prevent loops.
    @ObservationIgnored private var refreshedUploadURLJobIDs: Set<UUID> = []
    /// Tracks job IDs that have already received a delegate completion in this process so
    /// cold-launch `reconcile()` never races them.
    @ObservationIgnored private var receivedCompletionJobIDs: Set<UUID> = []
    @ObservationIgnored private var reconcileTask: Task<Void, Never>?

    init(
        transport: CheckinBackgroundTransport = BackgroundURLSessionTransport(),
        storageDirectory: URL = CheckinQueue.defaultStorageDirectory(),
        backgroundTasks: BackgroundTaskBeginner = SystemBackgroundTaskBeginner(),
        imageEncoder: @escaping @Sendable (UIImage) async -> Data? = { image in
            await Task.detached(priority: .userInitiated) { CheckinPhoto.jpeg(image) }.value
        },
        tokenProvider: @escaping () -> String? = { UntappdAPI.shared.token ?? Keychain.read("access_token") },
        onUnauthorized: @escaping () -> Void = { UntappdAPI.shared.onUnauthorized?() },
        notificationCenter: NotificationCenter = .default,
        isAppActive: @escaping () -> Bool = { UIApplication.shared.applicationState == .active },
        notificationAuthStatus: @escaping () async -> UNAuthorizationStatus = {
            await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        },
        scheduleFailureNotification: @escaping (UUID, String) -> Void = CheckinQueue.defaultScheduleFailureNotification,
        onSuccessHaptic: @escaping () -> Void = { UINotificationFeedbackGenerator().notificationOccurred(.success) },
        onCheckinSaved: @escaping @MainActor (Int, String, String, Venue?, Int?) -> Void = { bid, name, brewery, venue, checkinId in
            HadBeers.shared.add(bid)
            let had = BeerLite(bid: bid, name: name, brewery: brewery, hasHad: true)
            Task { await LocalIndex.shared.add(beers: [had]) }
            if let venue { VenueHistory.shared.record(venue, checkinId: checkinId) }
        },
        toastDuration: Duration = .seconds(2)
    ) {
        self.transport = transport
        self.storageDirectory = storageDirectory
        self.backgroundTasks = backgroundTasks
        self.imageEncoder = imageEncoder
        self.tokenProvider = tokenProvider
        self.onUnauthorized = onUnauthorized
        self.notificationCenter = notificationCenter
        self.isAppActive = isAppActive
        self.notificationAuthStatus = notificationAuthStatus
        self.scheduleFailureNotification = scheduleFailureNotification
        self.onSuccessHaptic = onSuccessHaptic
        self.onCheckinSaved = onCheckinSaved
        self.toastDuration = toastDuration
        self.transport.delegate = self
    }

    nonisolated static func defaultStorageDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport.appendingPathComponent("PendingCheckins", isDirectory: true)
    }

    nonisolated static func failureNotificationContent(beerName: String) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "Check-in failed"
        content.body = "\(beerName) couldn't be saved. Open Retappd to retry."
        return content
    }

    nonisolated static func defaultScheduleFailureNotification(jobID: UUID, beerName: String) {
        let request = UNNotificationRequest(
            identifier: "checkin-failed-\(jobID.uuidString)",
            content: failureNotificationContent(beerName: beerName),
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: Lifecycle & Background Events

    /// Loads persisted jobs, reconnects the background URLSession, and reconciles orphaned jobs.
    func start() {
        guard !started else { return }
        started = true
        (transport as? BackgroundURLSessionTransport)?.ensureSessionStarted()
        loadJobsFromDisk()
        let snapshot = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, $0.phase) })
        pendingBackgroundWorkCount += 1
        reconcileTask = Task {
            defer {
                pendingBackgroundWorkCount -= 1
                flushBackgroundCompletionHandlerIfReady()
            }
            await runReconcile(snapshot: snapshot)
        }
    }

    func handleBackgroundSessionEvents(identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == BackgroundURLSessionTransport.sessionIdentifier else {
            completionHandler()
            return
        }
        backgroundCompletionHandler = completionHandler
        backgroundEventsFinished = false
        start()
    }

    /// Reconciles persisted jobs against currently active background URLSession tasks.
    /// If `start()` already launched reconciliation, awaits that task instead of running twice.
    func reconcile() async {
        if let task = reconcileTask {
            await task.value
        } else {
            let snapshot = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, $0.phase) })
            await runReconcile(snapshot: snapshot)
        }
    }

    private func runReconcile(snapshot: [UUID: QueuedCheckin.Phase]) async {
        let active = await transport.activeTasks()
        let activeJobIDs = Set(active.compactMap { Self.parseTaskDescription($0.taskDescription)?.0 })

        var changed = false
        for i in jobs.indices {
            let job = jobs[i]
            // Only touch jobs that existed in the pre-await snapshot, haven't changed phase,
            // haven't received a delegate completion, and have no active background task.
            guard let snapPhase = snapshot[job.id],
                  snapPhase == job.phase,
                  !receivedCompletionJobIDs.contains(job.id),
                  !job.isFailed,
                  !activeJobIDs.contains(job.id) else {
                continue
            }

            switch job.phase {
            case .preparing:
                let lostPhoto = job.hasPhoto && !FileManager.default.fileExists(atPath: photoFileURL(for: job.id).path)
                if lostPhoto {
                    jobs[i].hasPhoto = false
                }
                jobs[i].phase = .failed(
                    step: .checkin,
                    message: lostPhoto
                        ? "Check-in was interrupted and its photo couldn't be recovered. Retry will check in without the photo."
                        : "Check-in was interrupted before it could be sent. Tap Retry to try again."
                )
                changed = true

            case .submittingCheckin:
                // Ambiguous whether Untappd received Step 1: surface as failed instead of double-posting.
                // Do not schedule a failure notification for reconcile-inferred failures.
                jobs[i].phase = .failed(
                    step: .checkin,
                    message: "Check-in was interrupted while sending. Check your feed before retrying."
                )
                changed = true

            case .uploadingPhoto(let checkinId, let uploadURL, let destinationURL):
                startStep2(jobID: job.id, checkinId: checkinId, uploadURL: uploadURL, destinationURL: destinationURL)

            case .completingPhoto(let checkinId, let destinationURL):
                startStep3(jobID: job.id, checkinId: checkinId, destinationURL: destinationURL)

            case .failed:
                break
            }
        }
        if changed { persistJobs() }
    }

    // MARK: Enqueue

    @discardableResult
    func enqueueNew(
        _ draft: NewCheckinDraft,
        beerName: String,
        breweryName: String,
        username: String,
        photo: UIImage?
    ) -> UUID {
        let job = QueuedCheckin(
            id: UUID(),
            username: username,
            createdAt: Date(),
            beerBid: draft.beerBid,
            beerName: beerName,
            breweryName: breweryName,
            hasPhoto: photo != nil,
            kind: .new(draft),
            phase: .preparing
        )
        jobs.append(job)
        persistJobs()
        Task { await prepareAndStartStep1(jobID: job.id, photo: photo) }
        return job.id
    }

    @discardableResult
    func enqueueEdit(
        _ original: Checkin,
        rating: Double,
        shout: String,
        serving: ServingType?,
        venue: Venue? = nil,
        taggedFriends: [User] = [],
        flavors: [FlavorTag] = [],
        shop: Venue?,
        username: String,
        photo: UIImage?
    ) -> UUID {
        let trimmed = shout.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = EditCheckinDraft(
            checkinId: original.id,
            beerBid: original.beerLite?.bid,
            venueFoursquareId: venue?.foursquareId,
            venueLat: venue?.lat,
            venueLng: venue?.lng,
            venue: venue,
            rating: rating,
            shout: trimmed,
            containerId: serving?.id,
            servingTypeName: serving?.name,
            taggedUserIds: taggedFriends.map(\.id),
            flavorIds: flavors.map(\.id),
            purchaseFoursquareId: shop?.foursquareId,
            shop: shop
        )
        let job = QueuedCheckin(
            id: UUID(),
            username: username,
            createdAt: Date(),
            beerBid: original.beerLite?.bid ?? 0,
            beerName: original.beer?.name ?? "Check-in",
            breweryName: original.brewery?.name ?? "",
            hasPhoto: photo != nil,
            kind: .edit(draft),
            phase: .preparing
        )
        editingCheckins[job.id] = EditingContext(
            original: original,
            taggedFriends: taggedFriends,
            flavorTags: flavors
        )
        jobs.append(job)
        persistJobs()
        Task { await prepareAndStartStep1(jobID: job.id, photo: photo) }
        return job.id
    }

    // MARK: Retry / Discard / Sign-out

    func retry(_ id: UUID) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }),
              case .failed(let step, _) = jobs[idx].phase else { return }
        refreshedUploadURLJobIDs.remove(id)

        withBackgroundTask("com.davidsansome.retappd.checkin.retry") {
            switch step {
            case .checkin:
                startStep1(jobID: id)
            case .photoUpload(let checkinId, let uploadURL, let destinationURL):
                // Idempotent: NEVER re-posts Step 1.
                startStep2(jobID: id, checkinId: checkinId, uploadURL: uploadURL, destinationURL: destinationURL)
            case .photoComplete(let checkinId, let destinationURL):
                // Idempotent: NEVER re-posts Step 1 or re-PUTs Step 2.
                startStep3(jobID: id, checkinId: checkinId, destinationURL: destinationURL)
            }
        }
    }

    func cancel(_ id: UUID) {
        discard(id)
    }

    func discard(_ id: UUID) {
        jobs.removeAll { $0.id == id }
        editingCheckins.removeValue(forKey: id)
        refreshedUploadURLJobIDs.remove(id)
        receivedCompletionJobIDs.remove(id)
        persistJobs()
        removeJobDirectory(id)
        Task { await transport.cancelTasks(matching: id) }
    }

    func cancelAllForSignOut() {
        let oldJobIDs = jobs.map(\.id)
        jobs.removeAll()
        editingCheckins.removeAll()
        refreshedUploadURLJobIDs.removeAll()
        receivedCompletionJobIDs.removeAll()
        toastClearTask?.cancel()
        toastClearTask = nil
        completedToast = nil
        persistJobs()
        for id in oldJobIDs { removeJobDirectory(id) }
        Task {
            for id in oldJobIDs {
                await transport.cancelTasks(matching: id)
            }
        }
    }

    // MARK: Step Execution

    private func prepareAndStartStep1(jobID: UUID, photo: UIImage?) async {
        await withBackgroundTaskAsync("com.davidsansome.retappd.checkin.enqueue") {
            if let photo {
                guard let jpeg = await imageEncoder(photo) else {
                    if let idx = jobs.firstIndex(where: { $0.id == jobID }) {
                        jobs[idx].hasPhoto = false
                    }
                    markFailed(
                        jobID: jobID,
                        step: .checkin,
                        message: "Couldn't prepare the photo for upload. Retry will check in without the photo."
                    )
                    return
                }
                guard jobs.contains(where: { $0.id == jobID }) else { return }
                do {
                    try ensureJobDirectory(jobID)
                    try writeProtected(jpeg, to: photoFileURL(for: jobID))
                } catch {
                    if let idx = jobs.firstIndex(where: { $0.id == jobID }) {
                        jobs[idx].hasPhoto = false
                    }
                    markFailed(
                        jobID: jobID,
                        step: .checkin,
                        message: "Couldn't save the photo for upload. Retry will check in without the photo."
                    )
                    return
                }
            }
            guard jobs.contains(where: { $0.id == jobID }) else { return }
            startStep1(jobID: jobID)
        }
    }

    private func startStep1(jobID: UUID) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        if jobs[idx].hasPhoto && !FileManager.default.fileExists(atPath: photoFileURL(for: jobID).path) {
            jobs[idx].hasPhoto = false
            persistJobs()
        }
        let job = jobs[idx]

        let apiRequest: APIRequest
        switch job.kind {
        case .new(let draft):
            apiRequest = .checkin(
                beer: draft.beerBid,
                foursquareId: draft.foursquareId,
                lat: draft.lat,
                lng: draft.lng,
                rating: draft.rating,
                shout: draft.shout,
                containerId: draft.containerId,
                taggedUserIds: draft.taggedUserIds,
                purchaseFoursquareId: draft.purchaseFoursquareId,
                flavorIds: draft.flavorIds,
                isPhoto: job.hasPhoto
            )
        case .edit(let draft):
            apiRequest = .editCheckin(draft: draft, isPhoto: job.hasPhoto)
        }

        let (urlRequest, bodyData) = buildAPIUploadRequest(apiRequest)
        let bodyURL = step1FormURL(for: jobID)
        do {
            try ensureJobDirectory(jobID)
            try writeProtected(bodyData, to: bodyURL)
        } catch {
            markFailed(jobID: jobID, step: .checkin, message: "Couldn't save check-in request to disk.")
            return
        }

        jobs[idx].phase = .submittingCheckin
        persistJobs()
        transport.startUpload(request: urlRequest, fromFile: bodyURL, taskDescription: Self.taskDescription(jobID, .step1))
    }

    private func startStep2(jobID: UUID, checkinId: Int, uploadURL: URL, destinationURL: URL) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        let photoURL = photoFileURL(for: jobID)
        guard FileManager.default.fileExists(atPath: photoURL.path) else {
            markFailed(
                jobID: jobID,
                step: .photoUpload(checkinId: checkinId, uploadURL: uploadURL, destinationURL: destinationURL),
                message: "The photo file is no longer available."
            )
            return
        }

        var req = URLRequest(url: uploadURL)
        req.httpMethod = "PUT"
        req.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        req.httpBody = nil

        jobs[idx].phase = .uploadingPhoto(checkinId: checkinId, uploadURL: uploadURL, destinationURL: destinationURL)
        persistJobs()
        transport.startUpload(request: req, fromFile: photoURL, taskDescription: Self.taskDescription(jobID, .step2))
    }

    private func startStep2Refresh(jobID: UUID, checkinId: Int, fallbackUploadURL: URL, fallbackDestinationURL: URL) {
        guard let job = jobs.first(where: { $0.id == jobID }) else { return }
        let refreshDraft: EditCheckinDraft
        switch job.kind {
        case .edit(let draft):
            refreshDraft = draft
        case .new(let draft):
            refreshDraft = EditCheckinDraft(
                checkinId: checkinId,
                beerBid: draft.beerBid,
                venueFoursquareId: draft.foursquareId,
                venueLat: draft.lat,
                venueLng: draft.lng,
                venue: draft.venue,
                rating: draft.rating,
                shout: draft.shout,
                containerId: draft.containerId,
                servingTypeName: nil,
                taggedUserIds: draft.taggedUserIds,
                flavorIds: draft.flavorIds,
                purchaseFoursquareId: draft.purchaseFoursquareId,
                shop: nil
            )
        }

        let apiRequest = APIRequest.editCheckin(draft: refreshDraft, isPhoto: true)
        let (urlRequest, bodyData) = buildAPIUploadRequest(apiRequest)
        let bodyURL = step2RefreshFormURL(for: jobID)
        do {
            try ensureJobDirectory(jobID)
            try writeProtected(bodyData, to: bodyURL)
        } catch {
            markFailed(
                jobID: jobID,
                step: .photoUpload(checkinId: checkinId, uploadURL: fallbackUploadURL, destinationURL: fallbackDestinationURL),
                message: "Couldn't refresh the photo upload link."
            )
            return
        }

        refreshedUploadURLJobIDs.insert(jobID)
        transport.startUpload(request: urlRequest, fromFile: bodyURL, taskDescription: Self.taskDescription(jobID, .step2refresh))
    }

    private func startStep3(jobID: UUID, checkinId: Int, destinationURL: URL) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        let apiRequest = APIRequest.photoUploadComplete(checkinId: checkinId, destination: destinationURL)
        let (urlRequest, bodyData) = buildAPIUploadRequest(apiRequest)
        let bodyURL = step3FormURL(for: jobID)
        do {
            try ensureJobDirectory(jobID)
            try writeProtected(bodyData, to: bodyURL)
        } catch {
            markFailed(
                jobID: jobID,
                step: .photoComplete(checkinId: checkinId, destinationURL: destinationURL),
                message: "Couldn't save photo completion request to disk."
            )
            return
        }

        jobs[idx].phase = .completingPhoto(checkinId: checkinId, destinationURL: destinationURL)
        persistJobs()
        transport.startUpload(request: urlRequest, fromFile: bodyURL, taskDescription: Self.taskDescription(jobID, .step3))
    }

    // MARK: CheckinBackgroundTransportDelegate

    func transportDidComplete(
        taskDescription: String?,
        response: HTTPURLResponse?,
        data: Data,
        error: Error?
    ) {
        guard let (jobID, stepTag) = Self.parseTaskDescription(taskDescription) else { return }
        guard let job = jobs.first(where: { $0.id == jobID }) else { return }

        withBackgroundTask("com.davidsansome.retappd.checkin.transition") {
            let handled: Bool
            switch stepTag {
            case .step1:
                handled = handleStep1Completion(job: job, response: response, data: data, error: error)
            case .step2:
                handled = handleStep2Completion(job: job, response: response, error: error)
            case .step2refresh:
                handled = handleStep2RefreshCompletion(job: job, response: response, data: data, error: error)
            case .step3:
                handled = handleStep3Completion(job: job, response: response, data: data, error: error)
            }
            // Only record after the callback actually processed a live phase (not a stale callback),
            // and only while the job still exists (finishJob clears it).
            if handled && jobs.contains(where: { $0.id == jobID }) {
                receivedCompletionJobIDs.insert(jobID)
            }
        }
    }

    func transportDidFinishBackgroundEvents() {
        backgroundEventsFinished = true
        flushBackgroundCompletionHandlerIfReady()
    }

    private func flushBackgroundCompletionHandlerIfReady() {
        guard backgroundEventsFinished, pendingBackgroundWorkCount == 0 else { return }
        let handler = backgroundCompletionHandler
        backgroundCompletionHandler = nil
        backgroundEventsFinished = false
        handler?()
    }

    // MARK: Step Completion Handlers

    @discardableResult
    private func handleStep1Completion(job: QueuedCheckin, response: HTTPURLResponse?, data: Data, error: Error?) -> Bool {
        // Only accept Step 1 completions while submitting, or when recovering from a
        // cold-launch reconcile() that marked `.submittingCheckin` failed before the
        // queued delegate callback arrived. Ignores stale/duplicate Step 1 responses.
        switch job.phase {
        case .submittingCheckin, .failed(step: .checkin, _):
            break
        default:
            return false
        }

        if let error {
            if error.isCancellation {
                // App-initiated cancellations remove the job before cancelling, so a cancellation
                // arriving for a still-present job came from the system (e.g. force-quit).
                markFailed(
                    jobID: job.id,
                    step: .checkin,
                    message: "Check-in was interrupted while sending. Check your feed before retrying.",
                    notify: false
                )
            } else {
                markFailed(jobID: job.id, step: .checkin, message: error.localizedDescription)
            }
            return true
        }

        let decoded: CheckinAddResponse
        do {
            try validateAPIResponse(data: data, response: response)
            decoded = try UntappdAPI.decode(CheckinAddResponse.self, from: data)
        } catch {
            markFailed(jobID: job.id, step: .checkin, message: error.localizedDescription)
            return true
        }

        if case .new(let draft) = job.kind {
            onCheckinSaved(job.beerBid, job.beerName, job.breweryName, draft.venue, decoded.checkinId)
            notificationCenter.post(name: .didCheckIn, object: nil)
        }

        guard job.hasPhoto else {
            finishJob(job, photoDestinationURL: nil)
            return true
        }

        let checkinId: Int?
        switch job.kind {
        case .new: checkinId = decoded.checkinId
        case .edit(let draft): checkinId = decoded.checkinId ?? draft.checkinId
        }

        guard let checkinId, let uploadURL = decoded.photoUploadURL, let destinationURL = decoded.photoDestinationURL else {
            markFailed(jobID: job.id, step: .checkin, message: APIError.decoding.localizedDescription)
            return true
        }

        startStep2(jobID: job.id, checkinId: checkinId, uploadURL: uploadURL, destinationURL: destinationURL)
        return true
    }

    @discardableResult
    private func handleStep2Completion(job: QueuedCheckin, response: HTTPURLResponse?, error: Error?) -> Bool {
        guard case .uploadingPhoto(let checkinId, let uploadURL, let destinationURL) = job.phase else { return false }
        let failedStep = QueuedCheckin.FailedStep.photoUpload(
            checkinId: checkinId,
            uploadURL: uploadURL,
            destinationURL: destinationURL
        )

        if let error {
            if error.isCancellation {
                markFailed(
                    jobID: job.id,
                    step: failedStep,
                    message: "Photo upload was interrupted. Tap Retry to try again.",
                    notify: false
                )
            } else {
                markFailed(jobID: job.id, step: failedStep, message: error.localizedDescription)
            }
            return true
        }

        let status = response?.statusCode ?? 0
        if status == 403 && !refreshedUploadURLJobIDs.contains(job.id) {
            // Presigned S3 upload URLs expire after ~120s; request a fresh URL via editCheckin.
            startStep2Refresh(
                jobID: job.id,
                checkinId: checkinId,
                fallbackUploadURL: uploadURL,
                fallbackDestinationURL: destinationURL
            )
            return true
        }

        guard (200..<300).contains(status) else {
            markFailed(jobID: job.id, step: failedStep, message: APIError.http(status).localizedDescription)
            return true
        }

        startStep3(jobID: job.id, checkinId: checkinId, destinationURL: destinationURL)
        return true
    }

    @discardableResult
    private func handleStep2RefreshCompletion(job: QueuedCheckin, response: HTTPURLResponse?, data: Data, error: Error?) -> Bool {
        guard case .uploadingPhoto(let checkinId, let oldUploadURL, let oldDestinationURL) = job.phase else { return false }
        let failedStep = QueuedCheckin.FailedStep.photoUpload(
            checkinId: checkinId,
            uploadURL: oldUploadURL,
            destinationURL: oldDestinationURL
        )

        if let error {
            if error.isCancellation {
                markFailed(
                    jobID: job.id,
                    step: failedStep,
                    message: "Photo upload was interrupted. Tap Retry to try again.",
                    notify: false
                )
            } else {
                markFailed(jobID: job.id, step: failedStep, message: error.localizedDescription)
            }
            return true
        }

        do {
            try validateAPIResponse(data: data, response: response)
            let decoded = try UntappdAPI.decode(CheckinAddResponse.self, from: data)
            guard let freshUploadURL = decoded.photoUploadURL,
                  let freshDestinationURL = decoded.photoDestinationURL else {
                throw APIError.decoding
            }
            startStep2(jobID: job.id, checkinId: checkinId, uploadURL: freshUploadURL, destinationURL: freshDestinationURL)
        } catch {
            markFailed(jobID: job.id, step: failedStep, message: error.localizedDescription)
        }
        return true
    }

    @discardableResult
    private func handleStep3Completion(job: QueuedCheckin, response: HTTPURLResponse?, data: Data, error: Error?) -> Bool {
        guard case .completingPhoto(let checkinId, let destinationURL) = job.phase else { return false }
        let failedStep = QueuedCheckin.FailedStep.photoComplete(checkinId: checkinId, destinationURL: destinationURL)

        if let error {
            if error.isCancellation {
                markFailed(
                    jobID: job.id,
                    step: failedStep,
                    message: "Photo completion was interrupted. Tap Retry to finish attaching the photo.",
                    notify: false
                )
            } else {
                markFailed(jobID: job.id, step: failedStep, message: error.localizedDescription)
            }
            return true
        }

        do {
            try validateAPIResponse(data: data, response: response)
        } catch {
            markFailed(jobID: job.id, step: failedStep, message: error.localizedDescription)
            return true
        }

        finishJob(job, photoDestinationURL: destinationURL)
        return true
    }

    // MARK: Completion & Failure

    private func finishJob(_ job: QueuedCheckin, photoDestinationURL: URL?) {
        jobs.removeAll { $0.id == job.id }
        refreshedUploadURLJobIDs.remove(job.id)
        receivedCompletionJobIDs.remove(job.id)
        persistJobs()
        removeJobDirectory(job.id)

        switch job.kind {
        case .new:
            // Step 1 already posted `.didCheckIn`; post again once the photo finishes so feeds show it.
            if job.hasPhoto {
                notificationCenter.post(name: .didCheckIn, object: nil)
            }
            showToast("Checked in \(job.beerName)")
        case .edit(let draft):
            Task { await ResponseCache.shared.remove(APIRequest.checkinView(draft.checkinId).cacheKey) }
            if let context = editingCheckins.removeValue(forKey: job.id) {
                var updated = context.original
                let oldRating = updated.rating
                updated.rating = draft.rating > 0 ? draft.rating : nil
                updated.comment = draft.shout.isEmpty ? nil : draft.shout
                updated.servingType = draft.servingTypeName
                updated.servingTypeId = draft.containerId
                updated.venue = draft.venue
                updated.taggedFriends = context.taggedFriends
                updated.friendTagsKnown = true
                updated.flavorTags = context.flavorTags
                updated.flavors = context.flavorTags.map(\.name)
                updated.flavorProfileKnown = true
                updated.retailVenue = draft.shop
                updated.retailVenueKnown = true
                if job.hasPhoto, let d = photoDestinationURL {
                    updated.photo = Checkin.Photo(small: d, medium: d, large: d)
                }
                let ratingChanged = oldRating != updated.rating
                notificationCenter.post(
                    name: .checkinEdited,
                    object: updated,
                    userInfo: ratingChanged ? ["ratingChanged": true] : nil
                )
            } else {
                // App was killed and relaunched before edit finished: trigger a feed/profile refresh.
                notificationCenter.post(name: .didCheckIn, object: nil)
            }
            showToast("Updated \(job.beerName)")
        }

        if isAppActive() {
            onSuccessHaptic()
        }
    }

    private func markFailed(jobID: UUID, step: QueuedCheckin.FailedStep, message: String, notify: Bool = true) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        jobs[idx].phase = .failed(step: step, message: message)
        let beerName = jobs[idx].beerName
        persistJobs()

        if notify && !isAppActive() {
            pendingBackgroundWorkCount += 1
            Task { [weak self] in
                guard let self else { return }
                defer {
                    self.pendingBackgroundWorkCount -= 1
                    self.flushBackgroundCompletionHandlerIfReady()
                }
                await self.withBackgroundTaskAsync("com.davidsansome.retappd.checkin.notify") {
                    let status = await self.notificationAuthStatus()
                    if status == .authorized {
                        self.scheduleFailureNotification(jobID, beerName)
                    }
                }
            }
        }
    }

    private func showToast(_ message: String) {
        let toast = CheckinCompletedToast(message: message)
        completedToast = toast
        toastClearTask?.cancel()
        let duration = toastDuration
        toastClearTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            if self?.completedToast?.id == toast.id {
                self?.completedToast = nil
            }
        }
    }

    // MARK: Request & Response Helpers

    private func buildAPIUploadRequest(_ r: APIRequest) -> (URLRequest, Data) {
        var req = UntappdAPI.shared.urlRequest(r)
        if let token = tokenProvider() {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        } else {
            req.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        let body = req.httpBody ?? Data()
        req.httpBody = nil
        return (req, body)
    }

    private struct Ignored: Decodable {}

    private func validateAPIResponse(data: Data, response: HTTPURLResponse?) throws {
        let status = response?.statusCode ?? 0
        let envelope = try? JSONDecoder().decode(Envelope<Ignored>.self, from: data)
        let meta = envelope?.meta
        if tokenProvider() != nil, status == 401 || meta?.code == 401 || meta?.errorType == "invalid_auth" {
            onUnauthorized()
            throw APIError.unauthorized
        }
        if let meta, meta.code != 200 {
            throw APIError.server(code: meta.code, detail: meta.errorDetail)
        }
        guard (200..<300).contains(status) else { throw APIError.http(status) }
    }

    // MARK: Background Task Helper

    private func withBackgroundTask(_ name: String, _ work: () -> Void) {
        var taskID: UIBackgroundTaskIdentifier = .invalid
        taskID = backgroundTasks.beginBackgroundTask(name: name) { [weak self] in
            let id = taskID
            taskID = .invalid
            Task { @MainActor [weak self] in
                self?.backgroundTasks.endBackgroundTask(id)
            }
        }
        defer {
            if taskID != .invalid {
                backgroundTasks.endBackgroundTask(taskID)
                taskID = .invalid
            }
        }
        work()
    }

    private func withBackgroundTaskAsync(_ name: String, _ work: () async -> Void) async {
        var taskID: UIBackgroundTaskIdentifier = .invalid
        taskID = backgroundTasks.beginBackgroundTask(name: name) { [weak self] in
            let id = taskID
            taskID = .invalid
            Task { @MainActor [weak self] in
                self?.backgroundTasks.endBackgroundTask(id)
            }
        }
        defer {
            if taskID != .invalid {
                backgroundTasks.endBackgroundTask(taskID)
                taskID = .invalid
            }
        }
        await work()
    }

    // MARK: Task Description

    static func taskDescription(_ jobID: UUID, _ step: CheckinStepTag) -> String {
        "\(jobID.uuidString)|\(step.rawValue)"
    }

    static func parseTaskDescription(_ description: String?) -> (UUID, CheckinStepTag)? {
        guard let description else { return nil }
        let parts = description.split(separator: "|", maxSplits: 1)
        guard parts.count == 2,
              let id = UUID(uuidString: String(parts[0])),
              let tag = CheckinStepTag(rawValue: String(parts[1])) else { return nil }
        return (id, tag)
    }

    // MARK: Disk Persistence

    private var jobsFileURL: URL { storageDirectory.appendingPathComponent("jobs.json") }
    private func jobDirectory(_ id: UUID) -> URL { storageDirectory.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func photoFileURL(for id: UUID) -> URL { jobDirectory(id).appendingPathComponent("photo.jpg") }
    private func step1FormURL(for id: UUID) -> URL { jobDirectory(id).appendingPathComponent("step1.form") }
    private func step2RefreshFormURL(for id: UUID) -> URL { jobDirectory(id).appendingPathComponent("step2refresh.form") }
    private func step3FormURL(for id: UUID) -> URL { jobDirectory(id).appendingPathComponent("step3.form") }

    private func ensureDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
    }

    private func ensureJobDirectory(_ id: UUID) throws {
        try ensureDirectory(storageDirectory)
        try ensureDirectory(jobDirectory(id))
    }

    private func writeProtected(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
    }

    private func loadJobsFromDisk() {
        guard let data = try? Data(contentsOf: jobsFileURL),
              let decoded = try? JSONDecoder().decode([QueuedCheckin].self, from: data) else {
            return
        }
        jobs = decoded
    }

    private func persistJobs() {
        do {
            try ensureDirectory(storageDirectory)
            let data = try JSONEncoder().encode(jobs)
            try writeProtected(data, to: jobsFileURL)
        } catch {
            // Disk write errors shouldn't crash the app; in-memory queue stays usable.
        }
    }

    private func removeJobDirectory(_ id: UUID) {
        try? FileManager.default.removeItem(at: jobDirectory(id))
    }
}

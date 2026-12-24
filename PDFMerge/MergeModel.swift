import StoreKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum PickPurpose: Equatable {
    case files, freshFiles, replace(UUID), template, slot(Int), batch(UUID, Int)

    var types: [UTType] { self == .template ? [.mergeTemplate] : [.pdf] }
    var multiple: Bool { self == .files || self == .freshFiles }
}

extension UTType {
    static let mergeTemplate = UTType(exportedAs: "com.hgsldswk.pdfmerge.template", conformingTo: .data)
}

struct ShareJob: Identifiable {
    let id = UUID()
    let items: [Any]
    var temporary: URL?
    var output: UUID?
    var toFiles = false
}

enum DeliveryOutcome: Equatable {
    case completed, cancelled, failed

    init(completed: Bool, error: Error?) {
        if error != nil { self = .failed }
        else { self = completed ? .completed : .cancelled }
    }
}

struct DeliveryFailure {
    let output: UUID?
    let toFiles: Bool

    var message: String {
        if output == nil { return L.t("delivery.otherFailed") }
        return toFiles ? L.t("delivery.saveFailed") : L.t("delivery.shareFailed")
    }
}

enum MergeDelivery { case pdf, orderCard }

enum PremiumFeature: String {
    case photos, batch, naming, history, stamp

    var title: String { L.t("premium.\(rawValue)") }
}

struct PremiumPreviewRequest {
    let id = UUID()
    let feature: PremiumFeature
    fileprivate let confirm: () -> Void
}

@MainActor
final class MergeModel: ObservableObject {
    @Published private(set) var library = Library()
    @Published private(set) var history = DraftHistory()
    @Published private(set) var ready = false
    @Published private(set) var loadFailed = false
    @Published private(set) var busy = false
    @Published private(set) var generationProgress: PDFWork.Progress?
    @Published private(set) var products: [Product] = []
    @Published private(set) var entitlement: Entitlement?
    @Published private(set) var showsWelcomePaywall = false
    @Published private(set) var premiumPreview: PremiumPreviewRequest?
    @Published private(set) var deliveryFailure: DeliveryFailure?
    @Published var issue: Issue?
    @Published var organizing = false
    @Published var result: Output?
    @Published var selectedPage: String?
    @Published var purchaseSheet = false
    @Published var shareRequested = false
    @Published private(set) var share: ShareJob?
    @Published var reviewCount = 0
    @Published var cleanupBytes: Int64?

    let workspace = Workspace()
    private let vault = EntitlementVault(service: "com.hgsldswk.pdfmerge")
    private var revision = 0
    private var firstSession = true
    private var eligibleReturn = false
    private var operation: Task<Void, Never>?
    private var changes: Task<Void, Never>?
    private var pendingReview: Task<Void, Never>?
    private var loading = false
    private var simulatedDeliveryFailure = false
    private let defaults = UserDefaults.standard
    private var localPrefix: String { Launch.testing ? "pdfmerge.ui." : "pdfmerge." }
    private var welcomeKey: String { localPrefix + "intro" }
    static let freeSourceLimit = 5
    static let freeTemplateLimit = 1
    static let freeHistoryDays = 30
    let proID = "com.hgsldswk.pdfmerge.pro"
    private let legacyTrialID = "com.hgsldswk.pdfmerge.trial"
    var now: Date {
        guard Launch.testing else { return .now }
        let fixtureDate = Date(timeIntervalSince1970: 1_794_571_200)
        return Launch.arguments.contains("-later") ? fixtureDate.addingTimeInterval(31 * 86_400) : fixtureDate
    }
    var pro: Bool { Launch.isFree || entitlement?.hasPro(at: now) == true }
    var draft: Draft { history.current }
    var canGenerate: Bool { draft.canGenerate && !draft.exceedsWorkLimits }

    var isWelcomeEligible: Bool {
        guard !Launch.isFree, let entitlement, !entitlement.purchasedPro,
              entitlement.trialDays == Entitlement.newTrialDays, entitlement.trialReceiptAt == nil,
              !defaults.bool(forKey: welcomeKey) else { return false }
        return !Launch.testing || (!Launch.arguments.contains("-skip-first-paywall") && !Launch.arguments.contains("-paywall"))
    }

    func start() async {
        guard !ready, !loading else { return }
        loading = true
        loadFailed = false
        defer { loading = false }
        do {
            let reset = Launch.testing && Launch.arguments.contains("-reset")
            let (saved, first) = try await workspace.load(testing: Launch.testing, reset: reset)
            library = saved
            history = saved.draft
            firstSession = first
            if library.grandfatheredHistory == nil {
                library.grandfatheredHistory = Set(saved.history.map(\.id))
            }
            if Launch.testing {
                if reset {
                    defaults.removeObject(forKey: welcomeKey)
                    defaults.removeObject(forKey: localPrefix + "previews")
                }
                let legacy = Launch.arguments.contains("-legacy-pro") || Launch.arguments.contains("-expired")
                let start = Launch.arguments.contains("-expired") ? now.addingTimeInterval(-31 * 86_400) : now
                var state = Entitlement(firstOpen: start, trialDays: legacy ? Entitlement.legacyTrialDays : Entitlement.newTrialDays)
                state.observe(start, free: false)
                state.purchasedPro = Launch.arguments.contains("-owned-pro")
                entitlement = state
            } else {
                let legacyWorkspace = !first && saved.grandfatheredHistory == nil
                let initial = try? await vault.initialize(at: .now, free: Launch.isFree, legacyWorkspace: legacyWorkspace)
                entitlement = initial?.0
            }
            if Launch.testing && Launch.arguments.contains("-sample-template") && library.templates.isEmpty {
                library.templates = [SavedTemplate(title: L.t("card.sample"), order: .sample, includeDate: true)]
            }
            try await persist()
        } catch {
            loadFailed = true
            issue = Issue.storage(error)
            return
        }

        ready = true
        if Launch.testing && Launch.arguments.contains("-paywall") { purchaseSheet = true }
        if !Launch.testing && !Launch.isFree {
            observeStore()
            Task { await readStore() }
            await readCurrentEntitlements()
            await readLatestTransactions()
        }
        if !Task.isCancelled { showsWelcomePaywall = isWelcomeEligible }
    }

    func markWelcomeShown() { defaults.set(true, forKey: welcomeKey) }

    func closeWelcome() { showsWelcomePaywall = false }

    func refreshClock() async {
        guard !Launch.testing else { return }
        do {
            entitlement = try await vault.update(at: .now, free: Launch.isFree)
        } catch {}
    }

    private func observeStore() {
        guard changes == nil else { return }
        changes = Task { [weak self] in
            for await update in StoreKit.Transaction.updates {
                guard let self else { return }
                await self.apply(update)
            }
        }
    }

    func readStore() async {
        guard !Launch.testing, !Launch.isFree else { return }
        if let loaded = try? await Product.products(for: [proID]) { products = loaded }
    }

    private func readCurrentEntitlements() async {
        for await item in StoreKit.Transaction.currentEntitlements { await apply(item, finish: false) }
    }

    private func readLatestTransactions() async {
        if let latest = await StoreKit.Transaction.latest(for: proID) { await apply(latest, finish: false) }
        if let latest = await StoreKit.Transaction.latest(for: legacyTrialID) { await apply(latest, finish: false) }
    }

    private func apply(_ update: VerificationResult<StoreKit.Transaction>, finish: Bool = true) async {
        guard case .verified(let transaction) = update, [proID, legacyTrialID].contains(transaction.productID) else { return }
        let isPro = transaction.productID == proID
        do {
            entitlement = try await vault.update(at: .now, free: false) { state in
                if isPro { state.purchasedPro = transaction.revocationDate == nil }
                else if transaction.revocationDate == nil { state.recordTrial(transaction.originalPurchaseDate) }
            }
            if finish { await transaction.finish() }
        } catch { self.issue = .purchaseFailed }
    }

    func purchase() async {
        guard let product = products.first(where: { $0.id == proID }) else { return }
        do {
            if case .success(let result) = try await product.purchase() {
                guard case .verified = result else { issue = .purchaseFailed; return }
                await apply(result)
            }
        } catch { self.issue = .purchaseFailed }
    }

    func restore() async {
        guard !Launch.testing else { return }
        do {
            try await AppStore.sync()
            await readCurrentEntitlements()
            await readLatestTransactions()
            await readStore()
        }
        catch { self.issue = .purchaseFailed }
    }

    private var usedPreviews: [String] { defaults.stringArray(forKey: localPrefix + "previews") ?? [] }

    func canPreview(_ feature: PremiumFeature) -> Bool {
        pro || !usedPreviews.contains(feature.rawValue)
    }

    func withPremiumPreview(_ feature: PremiumFeature, perform: @escaping () -> Void) {
        guard premiumPreview == nil else { return }
        cancelReview()
        if pro { perform(); return }
        guard canPreview(feature) else { purchaseSheet = true; return }
        premiumPreview = PremiumPreviewRequest(feature: feature, confirm: perform)
    }

    func resolvePremiumPreview(_ id: UUID, confirmed: Bool) {
        guard let request = premiumPreview, request.id == id else { return }
        premiumPreview = nil
        if confirmed { request.confirm() }
    }

    func completePreview(_ feature: PremiumFeature, whenFree: Bool) {
        guard whenFree, !usedPreviews.contains(feature.rawValue) else { return }
        defaults.set(usedPreviews + [feature.rawValue], forKey: localPrefix + "previews")
    }

    var canAddTemplate: Bool { pro || library.templates.count < Self.freeTemplateLimit }

    func canUseSourceCount(_ count: Int) -> Bool {
        pro || count <= Self.freeSourceLimit
    }

    func remainingSources(for purpose: PickPurpose) -> Int? {
        guard !pro, purpose.multiple else { return nil }
        let existing = purpose == .files ? draft.sources.count : 0
        return max(0, Self.freeSourceLimit - existing)
    }

    var visibleHistory: [Output] {
        if pro { return library.history }
        let cutoff = now.addingTimeInterval(-Double(Self.freeHistoryDays) * 86_400)
        return library.history.filter { $0.date >= cutoff || library.grandfatheredHistory?.contains($0.id) == true }
    }

    func openFullHistory(_ show: @escaping () -> Void) {
        withPremiumPreview(.history) {
            self.completePreview(.history, whenFree: !self.pro)
            show()
        }
    }

    private func persist() async throws {
        library.draft = history
        revision += 1
        try await workspace.save(library, revision: revision)
    }

    private func saveSoon() {
        Task {
            do { try await persist() }
            catch { self.issue = Issue.storage(error) }
        }
    }

    func edit(_ action: (inout Draft) -> Void) {
        history.edit(action)
        if !draft.pages.contains(where: { $0.id == selectedPage }) { selectedPage = nil }
        saveSoon()
    }

    func undo() { history.undo(); selectedPage = nil; saveSoon() }

    func recordMissingSourceSizes(_ ids: [UUID]) async {
        guard !ids.isEmpty else { return }
        let sizes = await workspace.sourceSizes(ids)
        guard !Task.isCancelled, !sizes.isEmpty else { return }
        history.recordSizes(sizes)
        saveSoon()
    }

    func closeWork() {
        result = nil
        organizing = false
        selectedPage = nil
        resetDeliveryFeedback()
        guard eligibleReturn, !firstSession, share == nil, !purchaseSheet else { return }
        eligibleReturn = false
        pendingReview?.cancel()
        pendingReview = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, !organizing, result == nil, share == nil, !purchaseSheet else { return }
            var candidate = library.stats
            if candidate.request(version: reviewVersion, firstSession: firstSession) { reviewCount += 1 }
        }
    }

    var reviewVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1" }
    var reviewedThisVersion: Bool { library.stats.lastRequest == reviewVersion }

    func markReviewRequested() {
        library.stats.markReviewRequested(version: reviewVersion)
        saveSoon()
    }

    func cancelReview() { pendingReview?.cancel() }

    func startWork(_ body: @escaping @MainActor () async throws -> Void) {
        guard ready, !busy else { return }
        busy = true
        cancelReview()
        operation = Task {
            defer { busy = false; operation = nil }
            do { try await body() }
            catch is CancellationError {}
            catch { self.issue = Issue.storage(error) }
        }
    }

    func cancel() { operation?.cancel() }

    func openTemplate(_ url: URL) {
        guard ready else { return }
        guard url.pathExtension.lowercased() == "pdfmergetemplate" else { return }
        importFiles([url], purpose: .template)
    }

    func importFiles(_ urls: [URL], purpose: PickPurpose) {
        guard !busy, let first = urls.first else { return }
        if case .replace(let id) = purpose, !draft.sources.contains(where: { $0.id == id }) { return }
        if let remaining = remainingSources(for: purpose), urls.count > remaining {
            purchaseSheet = true
            return
        }
        startWork {
            if purpose == .template { try self.activate(await self.workspace.template(at: first)); return }
            var sources: [Source] = []
            do {
                for url in (purpose.multiple ? urls : [first]) {
                    try Task.checkCancellation()
                    sources.append(try await self.workspace.add(url))
                }
                try Task.checkCancellation()
            } catch {
                await self.workspace.discard(sources)
                throw error
            }
            guard let source = sources.first else { return }
            switch purpose {
            case .files, .freshFiles:
                self.edit { draft in
                    if purpose == .freshFiles { draft = Draft() }
                    sources.forEach { draft.add($0) }
                }
                self.organizing = true
            case .replace(let id): self.edit { $0.add(source, replacing: id) }
            case .slot(let index): self.library.slots[index] = source
            case .batch(let id, let index):
                if let group = self.library.batch?.groups.firstIndex(where: { $0.id == id }) {
                    self.library.batch?.groups[group].files[index] = source
                }
            case .template: break
            }
            try await self.persist()
        }
    }

    func activate(_ order: PublicTemplate) throws {
        _ = try order.encoded()
        use(SavedTemplate(title: L.t("card.order"), order: order))
    }

    func use(_ template: SavedTemplate) {
        library.activeTemplate = template
        library.slots = [:]
        saveSoon()
    }

    func clearSlot(_ index: Int) { library.slots.removeValue(forKey: index); saveSoon() }
    func acceptSlot(_ index: Int) { library.slots[index]?.issue = nil; saveSoon() }

    func applyTemplate() -> Bool {
        guard let template = library.activeTemplate else { return false }
        let group = BatchGroup(files: library.slots)
        guard let arranged = group.draft(for: template.order) else { return false }
        guard canUseSourceCount(arranged.sources.count) else { purchaseSheet = true; return false }
        result = nil
        edit { $0 = arranged }
        organizing = true
        return true
    }

    func saveTemplate(_ template: SavedTemplate) {
        if let index = library.templates.firstIndex(where: { $0.id == template.id }) {
            library.templates[index] = template
        } else {
            guard canAddTemplate else { purchaseSheet = true; return }
            library.templates.append(template)
        }
        if library.activeTemplate?.id == template.id {
            if library.activeTemplate?.order != template.order { library.slots = [:] }
            library.activeTemplate = template
        }
        saveSoon()
    }

    func deleteTemplate(_ id: UUID) { library.templates.removeAll { $0.id == id }; saveSoon() }

    func suggestedOrder() -> PublicTemplate? {
        let sourceOrder = draft.sources.map(\.id).filter { id in draft.pages.contains { $0.source == id } }
        if let active = library.activeTemplate?.order,
           sourceOrder.count == active.slots.count,
           sourceOrder == active.slots.indices.compactMap({ library.slots[$0]?.id }) { return active }
        if Launch.testing && Launch.arguments.contains("-store-shots"), sourceOrder.count == 3 { return .sample }
        guard (1...PublicTemplate.limit).contains(sourceOrder.count) else { return nil }
        return PublicTemplate(sourceOrder.map { _ in .material })
    }

    private var matchingTemplate: SavedTemplate? {
        library.activeTemplate.flatMap { template in
            draft.sources.map(\.id) == template.order.slots.indices.compactMap { library.slots[$0]?.id } ? template : nil
        }
    }

    var canGenerateWithNamingRules: Bool { matchingTemplate?.hasNamingRules == true }

    func generateWithNamingRules() {
        guard canGenerateWithNamingRules, historyOutput == nil else { return }
        withPremiumPreview(.naming) { self.generate(useNamingPreview: !self.pro) }
    }

    private var historyOutput: Output? {
        library.history.first { $0.draftRevision == history.revision }
    }

    var showNamedGeneration: Bool { !pro && canGenerateWithNamingRules && historyOutput == nil }

    func generate(delivery: MergeDelivery = .pdf) { generate(delivery: delivery, useNamingPreview: false) }

    private func generate(delivery: MergeDelivery = .pdf, useNamingPreview: Bool) {
        let snapshot = draft
        guard !busy, canGenerate, result == nil else { return }
        let draftRevision = history.revision
        if let existing = historyOutput {
            openOutput(existing)
            startWork { try await self.deliver(existing, as: delivery) }
            return
        }
        let order = suggestedOrder()
        let active = matchingTemplate
        startWork {
            let name = active?.filename(date: self.now, sequence: self.library.stats.generated + 1,
                                        useRules: self.pro || useNamingPreview)
            do {
                let output = try await self.write(snapshot, order: order, name: name, draftRevision: draftRevision)
                self.completePreview(.naming, whenFree: useNamingPreview)
                self.eligibleReturn = false
                self.resetDeliveryFeedback()
                self.result = output
                try await self.deliver(output, as: delivery)
            } catch let failure as PDFWork.SourceFailure {
                self.edit { draft in
                    if let index = draft.sources.firstIndex(where: { $0.id == failure.id }) {
                        draft.sources[index].issue = failure.issue
                    }
                }
            }
        }
    }

    @discardableResult
    private func write(_ draft: Draft, order: PublicTemplate?, name: String? = nil, draftRevision: Int? = nil,
                       batchIndex: Int? = nil) async throws -> Output {
        let suggestion = name ?? "\(L.t("output.default"))-\(Naming.day(now))"
        let output = Output(name: Naming.unique(suggestion, existing: library.history), pageCount: draft.pages.count,
                            fileCount: draft.usedSources, date: now, order: order, draftRevision: draftRevision)
        let (updates, continuation) = AsyncStream<PDFWork.Progress>.makeStream(bufferingPolicy: .bufferingNewest(1))
        generationProgress = .assembling(0, draft.pages.count)
        let observeProgress = Task {
            for await update in updates {
                if Task.isCancelled { return }
                generationProgress = update
            }
        }
        defer {
            observeProgress.cancel()
            continuation.finish()
            generationProgress = nil
        }
        try await workspace.write(draft, output: output) { _ = continuation.yield($0) }
        let previous = library.stats
        let previousGroup = batchIndex.flatMap { library.batch?.groups[$0] }
        library.history.insert(output, at: 0)
        library.stats.generated(output.id)
        if !Launch.testing { library.stats.coreReviewProgress = .recording(library.stats.coreReviewProgress) }
        if let batchIndex {
            library.batch?.groups[batchIndex].result = output.id
            library.batch?.groups[batchIndex].issue = nil
        }
        do { try await persist() }
        catch {
            library.history.removeAll { $0.id == output.id }
            library.stats = previous
            if let batchIndex, let previousGroup { library.batch?.groups[batchIndex] = previousGroup }
            try? await workspace.clean("outputs", retaining: Set(library.history.map(\.id)))
            throw error
        }
        CoreReview.shared.record(library.stats.coreReviewProgress)
        return output
    }

    func openOutput(_ output: Output) {
        cancelReview()
        eligibleReturn = false
        resetDeliveryFeedback()
        result = output
    }

    func rename(_ output: Output, to name: String) {
        guard let index = library.history.firstIndex(where: { $0.id == output.id }), !Naming.clean(name).isEmpty else { return }
        library.history[index].name = Naming.unique(name, existing: library.history, except: output.id)
        result = library.history[index]
        saveSoon()
    }

    func sharePDF(_ output: Output, toFiles: Bool = false) {
        guard !busy, share == nil else { return }
        resetDeliveryFeedback()
        eligibleReturn = false
        startWork { try await self.deliver(output, as: .pdf, toFiles: toFiles) }
    }

    func resetDeliveryFeedback() {
        shareRequested = false
        deliveryFailure = nil
    }

    private func deliver(_ output: Output, as delivery: MergeDelivery, toFiles: Bool = false) async throws {
        try Task.checkCancellation()
        switch delivery {
        case .pdf:
            let url: URL
            do { url = try await workspace.handoff(output: output) }
            catch {
                try Task.checkCancellation()
                deliveryFailure = DeliveryFailure(output: output.id, toFiles: toFiles)
                return
            }
            if Task.isCancelled { await workspace.finishSharing(url); throw CancellationError() }
            present(ShareJob(items: [url], temporary: url, output: output.id, toFiles: toFiles))
        case .orderCard:
            guard let order = output.order else { return }
            let image = await Task.detached(priority: .userInitiated) { ShareCard.render(.order(order)) }.value
            try Task.checkCancellation()
            shareCard(image)
        }
    }

    func shareTemplate(_ order: PublicTemplate) {
        resetDeliveryFeedback()
        startWork {
            let url = try await self.workspace.handoff(template: order)
            if Task.isCancelled { await self.workspace.finishSharing(url); throw CancellationError() }
            self.present(ShareJob(items: [url], temporary: url))
        }
    }

    func shareCard(_ image: UIImage) {
        resetDeliveryFeedback()
        present(ShareJob(items: [image]))
    }

    func copy(_ text: String) {
        resetDeliveryFeedback()
        if !Launch.testing { UIPasteboard.general.string = text }
        shareRequested = true
    }

    private func present(_ job: ShareJob) {
        cancelReview()
        if Launch.testing {
            if Launch.arguments.contains("-delivery-outcomes"), job.output != nil {
                if job.toFiles {
                    finish(job, outcome: .cancelled)
                } else if !simulatedDeliveryFailure {
                    simulatedDeliveryFailure = true
                    finish(job, outcome: DeliveryOutcome(completed: false, error: CocoaError(.fileWriteUnknown)))
                } else {
                    shareRequested = true
                    finish(job, outcome: DeliveryOutcome(completed: true, error: nil))
                }
                return
            }
            shareRequested = true
            finish(job, outcome: .cancelled)
        } else { share = job }
    }

    func finish(_ job: ShareJob, outcome: DeliveryOutcome) {
        guard Launch.testing || share?.id == job.id else { return }
        share = nil
        if let url = job.temporary { Task { await workspace.finishSharing(url) } }
        if outcome == .failed { deliveryFailure = DeliveryFailure(output: job.output, toFiles: job.toFiles) }
        guard let output = job.output, outcome == .completed else { return }
        library.stats.delivered(output, on: now)
        eligibleReturn = result?.id == output
        saveSoon()
    }

    func acknowledge(_ output: UUID) { library.stats.acknowledge(output); saveSoon() }

    func beginBatch(_ template: SavedTemplate) -> Bool {
        guard canUseSourceCount(template.order.slots.count), canPreview(.batch) else { purchaseSheet = true; return false }
        if library.batch?.template.id != template.id || library.batch?.template.order != template.order {
            library.batch = BatchPlan(template: template)
        } else if library.batch?.template.order == template.order {
            library.batch?.template = template
        }
        saveSoon()
        return true
    }

    func addGroup() { library.batch?.groups.append(BatchGroup()); saveSoon() }

    func removeBatchFile(_ group: UUID, slot: Int, allow: Bool) {
        guard let index = library.batch?.groups.firstIndex(where: { $0.id == group }) else { return }
        if allow { library.batch?.groups[index].files[slot]?.issue = nil }
        else { library.batch?.groups[index].files.removeValue(forKey: slot) }
        saveSoon()
    }

    func generateBatch(only id: UUID? = nil) {
        guard !busy, let batch = library.batch, batch.groups.contains(where: {
            $0.result == nil && (id == nil || $0.id == id)
        }) else { return }
        guard canUseSourceCount(batch.template.order.slots.count) else { purchaseSheet = true; return }
        withPremiumPreview(.batch) { self.writeBatch(only: id, preview: !self.pro) }
    }

    private func writeBatch(only id: UUID?, preview: Bool) {
        guard let batch = library.batch else { return }
        guard canUseSourceCount(batch.template.order.slots.count) else { purchaseSheet = true; return }
        startWork {
            for (index, group) in batch.groups.enumerated() where group.result == nil && (id == nil || id == group.id) {
                try Task.checkCancellation()
                guard let draft = group.draft(for: batch.template.order) else {
                    self.library.batch?.groups[index].issue = .invalidPDF
                    continue
                }
                do {
                    let name = batch.template.filename(date: self.now, sequence: index + 1, useRules: true)
                    try await self.write(draft, order: batch.template.order, name: name, batchIndex: index)
                    self.completePreview(.batch, whenFree: preview)
                } catch is CancellationError { throw CancellationError() }
                catch let failure as PDFWork.SourceFailure {
                    if let slot = group.files.first(where: { $0.value.id == failure.id })?.key {
                        self.library.batch?.groups[index].files[slot]?.issue = failure.issue
                    }
                    self.library.batch?.groups[index].issue = failure.issue
                } catch { self.library.batch?.groups[index].issue = Issue.storage(error) }
            }
            try await self.persist()
        }
    }

    private var retained: Set<UUID> {
        var ids = Set<UUID>()
        for d in [draft] + history.previous {
            for s in d.sources { ids.insert(s.id) }
        }
        for s in library.slots.values { ids.insert(s.id) }
        for g in library.batch?.groups ?? [] {
            for f in g.files.values { ids.insert(f.id) }
        }
        return ids
    }

    func inspectCleanup() {
        startWork {
            let sources = try await self.workspace.bytes(in: "sources", retaining: self.retained)
            let outputs = try await self.workspace.bytes(in: "outputs", retaining: Set(self.library.history.map(\.id)))
            self.cleanupBytes = sources + outputs
        }
    }

    func cleanup() {
        startWork {
            try await self.workspace.clean("sources", retaining: self.retained)
            try await self.workspace.clean("outputs", retaining: Set(self.library.history.map(\.id)))
        }
    }

    func deleteOutput(_ output: Output) {
        startWork {
            let previous = self.library
            self.library.history.removeAll { $0.id == output.id }
            self.library.grandfatheredHistory?.remove(output.id)
            if let index = self.library.batch?.groups.firstIndex(where: { $0.result == output.id }) {
                self.library.batch?.groups[index].result = nil
            }
            self.library.stats.acknowledge(output.id)
            do { try await self.persist() }
            catch { self.library = previous; throw error }
            try await self.workspace.clean("outputs", retaining: Set(self.library.history.map(\.id)))
        }
    }
}

import StoreKit
import SwiftUI
import UIKit

@MainActor
struct CardScreen: View {
    @ObservedObject var model: MergeModel
    let content: CardContent
    @Environment(\.dismiss) private var dismiss
    @State private var bitmap: UIImage?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    if let bitmap {
                        Image(uiImage: bitmap).resizable().scaledToFit().frame(maxWidth: 295)
                            .clipShape(RoundedRectangle(cornerRadius: 18))
                            .accessibilityLabel(([content.title] + (content.order.map { order in order.slots.indices.map { order.title(at: $0) } } ?? []) + [content.topics]).joined(separator: " · "))
                            .accessibilityIdentifier("card.preview")
                    } else { ProgressView() }
                    MainAction(title: L.t("card.share"), id: "card.share", icon: "square.and.arrow.up") {
                        if let bitmap { model.shareCard(bitmap) }
                    }.disabled(bitmap == nil || model.busy)
                    if let order = content.order {
                        Text(L.t("card.importHint")).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        Button { if let code = try? order.code() { model.copy(code) } } label: {
                            Text(L.t("template.copyCode")).frame(minHeight: 44).contentShape(Rectangle())
                        }
                            .accessibilityIdentifier("card.copyCode")
                        Button { model.shareTemplate(order) } label: {
                            Text(L.t("template.shareFile")).frame(minHeight: 44).contentShape(Rectangle())
                        }
                            .accessibilityIdentifier("card.template")
                    }
                    Button { model.copy(content.topics) } label: {
                        Text(L.t("card.copyTopics")).frame(minHeight: 44).contentShape(Rectangle())
                    }.accessibilityIdentifier("card.copyTopics")
                    ShareFeedback(model: model)
                }.padding(16)
            }.background(Color(uiColor: .systemGroupedBackground))
                .navigationTitle(L.t("card.preview"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L.t("done")) { dismiss() }.accessibilityIdentifier("card.done") } }
        }.task {
            let value = content
            bitmap = await Task.detached(priority: .userInitiated) { ShareCard.render(value) }.value
        }.mergePresentations(model)
            .alert(L.t("error.title"), isPresented: Binding(get: { model.issue != nil }, set: { if !$0 { model.issue = nil } })) {
                Button(L.t("ok")) { model.issue = nil }
            } message: { Text(model.issue?.message ?? "") }
    }
}

@MainActor
struct SettingsScreen: View {
    @ObservedObject var model: MergeModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.requestReview) private var requestReview
    @State private var privacy = false
    @State private var restoring = false

    var body: some View {
        NavigationStack {
            List {
                if !Launch.isFree {
                    Button { model.purchaseSheet = true } label: {
                        PremiumHero(owned: model.entitlement?.purchasedPro == true, compact: true)
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .accessibilityIdentifier("settings.pro")
                    Button(L.t("purchase.restore")) {
                        restoring = true
                        Task { await model.restore(); restoring = false }
                    }.accessibilityIdentifier("settings.restore").disabled(restoring)
                }
                Button(L.t("settings.cleanup"), action: model.inspectCleanup).accessibilityIdentifier("settings.cleanup")
                Button(L.t("settings.privacy")) { privacy = true }.accessibilityIdentifier("settings.privacy")
                Button(L.t("settings.rate")) {
                    if Launch.testing { model.shareRequested = true }
                    else if let url = Launch.storeURL, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                        parts.queryItems = [URLQueryItem(name: "action", value: "write-review")]
                        if let address = parts.url { openURL(address) }
                    } else { requestReview() }
                }.accessibilityIdentifier("settings.rate")
                ShareFeedback(model: model)
            }.disabled(model.busy)
                .navigationTitle(L.t("settings"))
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L.t("done")) { dismiss() }.accessibilityIdentifier("settings.done") } }
        }.mergePresentations(model, active: !privacy)
            .sheet(isPresented: $privacy) {
                NavigationStack {
                    ScrollView { Text(L.t("settings.privacyBody")).frame(maxWidth: .infinity, alignment: .leading).padding() }
                        .navigationTitle(L.t("settings.privacy"))
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L.t("done")) { privacy = false }.accessibilityIdentifier("privacy.done") } }
                }
            }
            .alert(L.t("settings.cleanup"), isPresented: Binding(get: { model.cleanupBytes != nil }, set: { if !$0 { model.cleanupBytes = nil } })) {
                Button(L.t("settings.clean"), role: .destructive, action: model.cleanup)
                Button(L.t("cancel"), role: .cancel) {}
            } message: {
                Text(L.f("settings.cleanupDetail", ByteCountFormatter.string(fromByteCount: model.cleanupBytes ?? 0, countStyle: .file)))
            }
            .alert(L.t("error.title"), isPresented: Binding(get: { model.issue != nil && !model.purchaseSheet }, set: { if !$0 { model.issue = nil } })) {
                Button(L.t("ok")) { model.issue = nil }
            } message: { Text(model.issue?.message ?? "") }
    }
}

@MainActor
struct PurchaseScreen: View {
    @ObservedObject var model: MergeModel
    var introduction = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var working = false

    private var owned: Bool { model.entitlement?.purchasedPro == true }
    private var paid: Product? { model.products.first { $0.id == model.proID } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    PremiumHero(owned: false, compact: false)
                    if !owned, let days = model.entitlement?.remainingDays(at: model.now), days > 0 {
                        Label(L.f("purchase.remaining", days), systemImage: "clock")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .accessibilityIdentifier("purchase.remaining")
                    }
                    VStack(alignment: .leading, spacing: 15) {
                        benefit("premium.capacity", "premium.capacityBenefit", icon: "doc.on.doc.fill", color: mergeAccent)
                        benefit("premium.history", "premium.historyBenefit", icon: "clock.arrow.circlepath", color: .teal)
                        benefit("premium.naming", "premium.namingBenefit", icon: "textformat", color: .purple)
                        benefit("premium.batch", "premium.batchBenefit", icon: "square.stack.3d.up.fill", color: .indigo)
                        benefit("premium.photos", "premium.photosBenefit", icon: "photo.on.rectangle", color: .pink)
                        benefit("premium.stamp", "premium.stampBenefit", icon: "seal.fill", color: .red)
                    }
                    .padding(16)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
                    comparison
                    if typeSize.isAccessibilitySize { footer }
                }
                .frame(maxWidth: 540)
                .padding(18)
                .frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .safeAreaInset(edge: .bottom, spacing: 0) { if !typeSize.isAccessibilitySize { footer } }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if introduction {
                        Button { dismiss() } label: {
                            Image(systemName: "xmark")
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(L.t("done"))
                        .accessibilityIdentifier("purchase.close")
                    } else {
                        Button(L.t("done")) { dismiss() }
                            .font(.subheadline.weight(.semibold))
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("purchase.done")
                    }
                }
            }
        }.alert(L.t("error.title"), isPresented: Binding(get: { model.issue != nil }, set: { if !$0 { model.issue = nil } })) {
            Button(L.t("ok")) { model.issue = nil }
        } message: { Text(model.issue?.message ?? "") }
    }

    private func benefit(_ title: String, _ detail: String, icon: String, color: Color) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .frame(width: 40, height: 40)
                .foregroundStyle(color)
                .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 11))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(L.t(title)).font(.headline)
                Text(L.t(detail)).font(.subheadline).foregroundStyle(.secondary)
            }.fixedSize(horizontal: false, vertical: true)
        }.accessibilityElement(children: .combine)
    }

    private var comparison: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
                Text(L.t("purchase.freePlan")).foregroundStyle(.secondary)
                Text(L.t("purchase.premiumPlan")).foregroundStyle(mergeAccent)
            }.font(.subheadline.bold())
            Divider().gridCellUnsizedAxes(.horizontal)
            comparisonRow("purchase.pdfs", "purchase.freePDFs", "purchase.morePDFs")
            comparisonRow("template.saved", "purchase.oneTemplate", "purchase.moreTemplates")
            comparisonRow("purchase.history", "purchase.recentHistory", "premium.history")
            comparisonRow("purchase.output", "purchase.basicOutput", "purchase.advancedOutput")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(mergeAccent.opacity(0.09), in: RoundedRectangle(cornerRadius: 20))
    }

    private func comparisonRow(_ label: String, _ free: String, _ premium: String) -> some View {
        GridRow {
            Text(L.t(label)).fontWeight(.semibold)
            Text(L.t(free)).foregroundStyle(.secondary)
            Text(L.t(premium))
        }.font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var footer: some View {
        VStack(spacing: 6) {
            if owned {
                Label(L.t("purchase.owned"), systemImage: "checkmark.circle.fill")
                    .font(.headline).foregroundStyle(mergeAccent)
                    .accessibilityIdentifier("purchase.owned")
            } else {
                MainAction(title: paid.map { L.f("purchase.price", $0.displayPrice) }
                           ?? (Launch.testing ? L.t("purchase.samplePrice") : L.t("purchase.title")),
                           id: "purchase.buy", icon: "lock.open.fill", subtitle: L.t("purchase.lifetime")) {
                    perform { await model.purchase() }
                }.disabled((paid == nil && !(Launch.testing && Launch.arguments.contains("-paywall"))) || working)
                if paid == nil && !Launch.testing {
                    Button(L.t("purchase.reload")) { perform { await model.readStore() } }
                        .font(.footnote).frame(minHeight: 44).disabled(working)
                        .accessibilityIdentifier("purchase.reload")
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { purchaseLinks }
                VStack(spacing: 0) { purchaseLinks }
            }.font(.footnote)
            if introduction {
                Button(L.t("purchase.continueFree")) { dismiss() }
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("purchase.continueFree")
            }
            if working { ProgressView() }
        }
        .frame(maxWidth: 540)
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }

    @ViewBuilder private var purchaseLinks: some View {
        Text(L.t("purchase.noRecurring")).foregroundStyle(.secondary)
        Button(L.t("purchase.restore")) { perform { await model.restore() } }
            .frame(minHeight: 44).disabled(working)
            .accessibilityIdentifier("purchase.restore")
    }

    private func perform(_ action: @escaping @MainActor () async -> Void) {
        working = true
        Task { await action(); working = false }
    }
}

private struct PremiumHero: View {
    let owned: Bool
    let compact: Bool

    var body: some View {
        HStack(spacing: compact ? 12 : 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L.t(owned ? "purchase.owned" : "purchase.title"))
                    .font(compact ? .headline : .title.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(compact ? "settings.premiumTitle" : "purchase.title")
                Text(L.t(compact ? "purchase.lifetime" : "purchase.hero"))
                    .font(compact ? .footnote : .subheadline)
                    .foregroundStyle(.white.opacity(0.92))
            }.frame(maxWidth: .infinity, alignment: .leading)
            ZStack {
                RoundedRectangle(cornerRadius: 14).fill(.white.opacity(0.13)).rotationEffect(.degrees(10))
                Image(systemName: "doc.on.doc.fill")
                    .font(.system(size: compact ? 22 : 34, weight: .semibold))
                    .rotationEffect(.degrees(-9))
            }
            .frame(width: compact ? 42 : 65, height: compact ? 45 : 71)
            .accessibilityHidden(true)
        }
        .padding(compact ? 16 : 20)
        .foregroundStyle(.white)
        .background(
            LinearGradient(colors: [mergeBlue, Color(red: 0.16, green: 0.16, blue: 0.43)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 20)
        )
    }
}

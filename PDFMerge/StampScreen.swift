import SwiftUI
import UIKit

@MainActor
struct StampScreen: View {
    let output: Output
    @ObservedObject var model: MergeModel
    let close: () -> Void
    @AppStorage("hanko.v1.text") private var text = ""
    @AppStorage("hanko.v1.company") private var company = ""
    @AppStorage("hanko.v1.shape") private var shape = Hanko.Shape.round.rawValue
    @AppStorage("hanko.v1.color") private var colorHex = "D0312D"
    @State private var corner = HankoStamp.Corner.bottomRight
    @State private var allPages = false
    @State private var stamped: URL?
    @State private var failed = false
    @State private var previewing = false

    private var hanko: Hanko {
        Hanko(shape: Hanko.Shape(rawValue: shape) ?? .round, text: text, company: company, colorHex: colorHex, date: Date())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        Image(uiImage: hanko.image()).resizable().scaledToFit().frame(width: 120, height: 120)
                            .accessibilityIdentifier("stamp.preview")
                        Spacer()
                    }
                }
                Section(L.t("stamp.style")) {
                    Picker(L.t("stamp.shape"), selection: $shape) {
                        Text(L.t("stamp.round")).tag(Hanko.Shape.round.rawValue)
                        Text(L.t("stamp.square")).tag(Hanko.Shape.square.rawValue)
                        Text(L.t("stamp.date")).tag(Hanko.Shape.date.rawValue)
                    }
                    .pickerStyle(.segmented)
                    TextField(L.t("stamp.name"), text: $text).accessibilityIdentifier("stamp.name")
                    if shape == Hanko.Shape.date.rawValue {
                        TextField(L.t("stamp.company"), text: $company)
                    }
                    Picker(L.t("stamp.color"), selection: $colorHex) {
                        Text(L.t("stamp.red")).tag("D0312D")
                        Text(L.t("stamp.vermilion")).tag("E2502A")
                        Text(L.t("stamp.blue")).tag("1F4E9C")
                    }
                }
                Section(L.t("stamp.place")) {
                    Picker(L.t("stamp.corner"), selection: $corner) {
                        Text(L.t("stamp.bottomRight")).tag(HankoStamp.Corner.bottomRight)
                        Text(L.t("stamp.topRight")).tag(HankoStamp.Corner.topRight)
                        Text(L.t("stamp.bottomLeft")).tag(HankoStamp.Corner.bottomLeft)
                    }
                    Toggle(L.t("stamp.allPages"), isOn: $allPages)
                }
                Section {
                    if let stamped {
                        ShareLink(item: stamped) { Label(L.t("stamp.share"), systemImage: "square.and.arrow.up") }
                            .accessibilityIdentifier("stamp.shareLink")
                    } else {
                        Button {
                            if previewing { Task { await apply() } }
                            else { model.withPremiumPreview(.stamp) { Task { await apply() } } }
                        } label: { Label(L.t("stamp.apply"), systemImage: "seal") }
                            .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                            .accessibilityIdentifier("stamp.apply")
                    }
                    if failed { Text(L.t("stamp.failed")).foregroundStyle(.red).font(.footnote) }
                    Text(L.t("stamp.note")).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(L.t("stamp.title"))
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L.t("done"), action: close).accessibilityIdentifier("stamp.done") } }
            .onChange(of: text) { _, _ in stamped = nil }
            .onChange(of: shape) { _, _ in stamped = nil }
            .onChange(of: colorHex) { _, _ in stamped = nil }
            .onChange(of: corner) { _, _ in stamped = nil }
            .onChange(of: allPages) { _, _ in stamped = nil }
        }
        .mergePresentations(model)
    }

    private func apply() async {
        failed = false
        do {
            let source = try await model.workspace.outputURL(output.id)
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let base = (output.name as NSString).deletingPathExtension
            let url = dir.appendingPathComponent(base + " (stamped).pdf")
            _ = try HankoStamp.write(source: source, to: url, hanko: hanko, corner: corner, allPages: allPages)
            stamped = url
            if !model.pro {
                previewing = true
                model.completePreview(.stamp, whenFree: true)
            }
        } catch {
            failed = true
        }
    }
}

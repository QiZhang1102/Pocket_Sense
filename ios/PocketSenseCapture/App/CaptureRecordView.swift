import SwiftUI

private struct ExportItem: Identifiable {
    let id = UUID()
    let url: URL
}

struct CaptureRecordView: View {
    let record: SavedCapture
    let records: [SavedCapture]
    let onSample: () -> Void
    let onRepeat: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var working = false
    @State private var exportItem: ExportItem?
    @State private var errorText: String?
    @State private var temporaryURL: URL?
    @State private var confirmRemoval = false
    var onRemove: () -> Void = {}

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(record.latestMeasurement?.targetName ?? (record.isDemo ? "模拟记录" : "已保存的照片"))
                        .font(.system(.largeTitle, design: .serif, weight: .semibold))
                    Text(record.createdAt.formatted(date: .long, time: .standard) + (record.isDemo ? " · 模拟" : ""))
                        .font(.subheadline).foregroundStyle(Palette.secondary)
                    if let m = record.latestMeasurement {
                        let comparisons = CaptureHistory.comparisons(for: m, in: record, records: records)
                        ColorReadout(reading: m.reading)
                        if !m.lighting.isEmpty { Label(m.lighting, systemImage: "lightbulb").font(.subheadline) }
                        if let comparison = comparisons.first {
                            RepeatComparison(reading: m.reading, previous: comparison.measurement)
                        }
                        ReadingSeries(current: m, comparisons: comparisons)
                        ActionButton(title: "换灯再测同一处", icon: "repeat", action: onRepeat)
                        if record.measurements.count > 1 {
                            DisclosureGroup("这组照片的其他取色") {
                                ForEach(record.measurements.dropLast().reversed(), id: \.id) { old in
                                    HStack {
                                        ColorChip(reading: old.reading, size: 26)
                                        Text(old.targetName); Spacer()
                                        Text(old.reading.hex).font(.system(.subheadline, design: .monospaced))
                                    }
                                }
                            }.font(.subheadline)
                        }
                    }
                    if !record.isDemo || record.demoWarmLight != nil {
                        Button(action: onSample) {
                            Label(record.latestMeasurement == nil ? "从这组照片取色" : "重新点选照片取色", systemImage: "eyedropper")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }.buttonStyle(.bordered)
                    }
                    DisclosureGroup("原始照片与拍摄参数") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text([record.device, record.camera].joined(separator: " · ")).font(.footnote)
                            ForEach(record.exportNames, id: \.self) { name in
                                Text(name).font(.system(.footnote, design: .monospaced))
                            }
                            ForEach(Array(record.warnings.enumerated()), id: \.offset) { _, warning in
                                Text(warning).font(.footnote).foregroundStyle(Palette.secondary)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                    }.font(.subheadline)
                    ActionButton(title: working ? "正在生成 ZIP…" : "导出 ZIP 到文件",
                                 icon: "square.and.arrow.up", disabled: working) { export() }
                    Button("删除这条本机记录", role: .destructive) { confirmRemoval = true }
                        .font(.footnote).frame(maxWidth: .infinity, minHeight: 44).disabled(working)
                }.padding(20)
            }
            .background(Palette.paper.ignoresSafeArea()).foregroundStyle(Palette.ink)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }.disabled(working)
                }
            }
        }
        .interactiveDismissDisabled(working)
        .sheet(item: $exportItem, onDismiss: clearTemporary) { item in
            FilesExporter(url: item.url, finished: { exportItem = nil })
        }
        .confirmationDialog("删除此记录和这组本机照片？", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("删除本机记录", role: .destructive) {
                do {
                    try CaptureBundleStore.remove(record)
                    onRemove()
                    dismiss()
                } catch { errorText = error.localizedDescription }
            }
            Button("取消", role: .cancel) {}
        }
        .alert("操作未完成", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(errorText ?? "") }
    }

    private func export() {
        guard !working else { return }
        working = true
        Task {
            defer { working = false }
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try CaptureBundleStore.archive(record)
                }.value
                temporaryURL = url
                exportItem = ExportItem(url: url)
            } catch { errorText = error.localizedDescription }
        }
    }

    private func clearTemporary() {
        if let temporaryURL { try? FileManager.default.removeItem(at: temporaryURL) }
        temporaryURL = nil
    }
}

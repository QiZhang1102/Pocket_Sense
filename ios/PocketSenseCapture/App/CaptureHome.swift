import SwiftUI

private enum ColorInput {
    case capture(CameraPair)
    case demo(warm: Bool, stable: Bool)
    case saved(SavedCapture)
}

struct CaptureHome: View {
    @StateObject private var camera = CameraEngine()
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @State private var stable = true
    @State private var tab = 0
    @State private var cameraRequested = false
    @State private var input: ColorInput?
    @State private var sample: ObjectColorSample?
    @State private var reading: ObjectColorReading?
    @State private var point = CGPoint(x: 0.5, y: 0.5)
    @State private var sampleID = UUID()
    @State private var issue = ""
    @State private var busy = false
    @State private var records = [SavedCapture]()
    @State private var selected: SavedCapture?
    @State private var reference: SavedCapture?
    @State private var stored: SavedCapture?
    @State private var target = ""
    @State private var lighting = ""
    @State private var errorText: String?

    var body: some View {
        TabView(selection: $tab) {
            capturePage.tabItem { Label("取色", systemImage: "eyedropper") }.tag(0)
            library.tabItem { Label("记录", systemImage: "square.stack.3d.up") }.tag(1)
        }
        .preferredColorScheme(.light)
        .onAppear { reload() }
        .onChange(of: tab) { _, _ in updateCamera() }
        .onChange(of: phase) { _, newPhase in if newPhase != .inactive { updateCamera() } }
        .sheet(item: $selected) { record in
            CaptureRecordView(record: record, records: records, onSample: {
                selected = nil; tab = 0; reference = nil
                prepare(.saved(record))
            }, onRepeat: {
                selected = nil; startAgain(comparing: record)
            }, onRemove: reload)
        }
        .alert("操作未完成", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(errorText ?? "") }
    }

    private var capturePage: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        HStack {
                            Label("PocketSense", systemImage: "drop.fill").font(.headline).foregroundStyle(Palette.teal)
                            Spacer()
                            Label("本地取色", systemImage: "lock").font(.caption).foregroundStyle(Palette.secondary)
                        }.id("top")
                        Text(input == nil ? "物体取色" : "取色结果")
                            .font(.system(.largeTitle, design: .serif, weight: .semibold)).accessibilityAddTraits(.isHeader)
                        if input == nil { captureControls } else { resultControls }
                    }.padding(20)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: input == nil) { _, _ in scroll.scrollTo("top", anchor: .top) }
            }.background(Palette.paper.ignoresSafeArea()).foregroundStyle(Palette.ink)
        }
    }

    @ViewBuilder private var captureControls: some View {
        Picker("拍摄模式", selection: $stable) {
            Text("稳定取色").tag(true)
            Text("闪光双拍").tag(false)
        }
        .pickerStyle(.segmented)
        .disabled(busy || camera.isCapturing || reference != nil)
        if let previous = reference?.latestMeasurement {
            Label("再测 · \(previous.targetName)", systemImage: "repeat").font(.headline).foregroundStyle(Palette.teal)
            Text("对准上次取色的位置，保持拍摄距离、角度一致。每组拍完再换灯光。").foregroundStyle(Palette.secondary)
        } else {
            Text(stable
                 ? "将纯色区域对准中心。手机会自动关灯、补光、关灯，连拍三张。拍完前请保持手机和外部灯光不动。"
                 : "将纯色区域对准中心。手机连拍闪光和环境光两张照片，估算 HEX 和 RGB。")
                .foregroundStyle(Palette.secondary)
        }
        ZStack {
            if cameraRequested && reference?.isDemo != true {
                Color(white: 0.13)
                CameraPreview(session: camera.session)
            } else { FieldIllustration() }
            FramingMark().stroke(.white, lineWidth: 2).frame(width: 44, height: 44)
                .shadow(color: .black.opacity(0.5), radius: 1)
        }
        .aspectRatio(1.65, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 20))
        .accessibilityLabel(cameraRequested && reference?.isDemo != true ? "后置主摄取景框，目标居中" : "包装盒取景示意")
        if reference?.isDemo == true {
            Text("从下方选择模拟灯光，观察同一块印色的读数。").font(.subheadline).foregroundStyle(Palette.secondary)
        } else if cameraRequested {
            Text(camera.status).font(.subheadline).foregroundStyle(Palette.secondary)
            let ready = stable ? camera.canCaptureStable : camera.canCapture
            ActionButton(title: camera.isCapturing ? "正在拍摄…" : (stable ? "三帧取色" : "双拍取色"),
                         icon: "camera.fill", disabled: !ready || camera.isCapturing || busy) { capture() }
            if camera.isCapturing {
                Button("取消拍摄") { camera.cancelCapture() }.frame(maxWidth: .infinity, minHeight: 44)
            }
            if camera.needsSettings {
                Button("打开相机权限设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            } else if !ready && !camera.isCapturing {
                if stable && camera.canCapture {
                    Text("当前无法使用固定补光。可以稍后重试，或另拍一组闪光双拍。")
                        .font(.footnote).foregroundStyle(Palette.secondary)
                }
                Button("重新检测相机") { camera.start() }
            }
            if !camera.capabilities.isEmpty {
                DisclosureGroup("设备详情") {
                    ForEach(camera.capabilities, id: \.self) { Text($0).font(.footnote).frame(maxWidth: .infinity, alignment: .leading) }
                }.font(.footnote)
            }
        } else {
            ActionButton(title: "打开相机", icon: "camera.fill") {
                cameraRequested = true; updateCamera()
            }
        }
        if reference?.isDemo != false {
            Menu {
                Button("日光示例") { prepare(.demo(warm: false, stable: stable)) }
                Button("暖灯示例") { prepare(.demo(warm: true, stable: stable)) }
            } label: {
                Label("试用模拟包装盒", systemImage: "shippingbox").frame(maxWidth: .infinity, minHeight: 42)
            }.font(.subheadline.weight(.semibold)).disabled(busy || camera.isCapturing)
        }
        if reference != nil {
            Button("改测新物体或切换模式") { startAgain(comparing: nil) }.frame(maxWidth: .infinity).disabled(busy)
        }
    }

    @ViewBuilder private var resultControls: some View {
        if let reading {
            ColorReadout(reading: reading)
        } else if issue.isEmpty {
            ProgressView("正在手机上分析照片…").padding(.vertical)
        }
        if !issue.isEmpty {
            PaperCard { Label(issue, systemImage: "viewfinder").font(.subheadline) }
        }
        if let sample {
            SamplePicker(image: sample.preview, point: point, choose: choose)
            Text("轻点照片可换位置。选择均匀的颜色，避开字边和反光。")
                .font(.footnote).foregroundStyle(Palette.secondary)
        }
        if let warm = demoLight {
            Label(warm ? "模拟包装盒 · 暖灯" : "模拟包装盒 · 日光", systemImage: "square.grid.3x3")
                .font(.footnote).foregroundStyle(Palette.secondary)
        }
        if let reading, let previous = reference?.latestMeasurement, comparableSources {
            RepeatComparison(reading: reading, previous: previous)
        }
        if let reading {
            if let stored {
                if let m = stored.latestMeasurement {
                    ReadingSeries(current: m, comparisons: CaptureHistory.comparisons(for: m, in: stored, records: records))
                }
                Label("已保存 · \(stored.latestMeasurement?.targetName ?? target)", systemImage: "checkmark.circle.fill")
                    .font(.headline).foregroundStyle(Palette.teal)
                ActionButton(title: "换灯再测同一处", icon: "repeat") { startAgain(comparing: stored) }
                Button("测新物体") { startAgain(comparing: nil) }.frame(maxWidth: .infinity, minHeight: 44)
            } else {
                PaperCard {
                    Text("这次测的是").font(.subheadline.bold())
                    TextField("例如：空格键中央", text: $target).textFieldStyle(.roundedBorder)
                        .disabled(reference != nil).accessibilityLabel("取色对象名称").submitLabel(.done)
                    TextField("照明备注（选填，如窗边、暖灯）", text: $lighting)
                        .textFieldStyle(.roundedBorder).accessibilityLabel("照明备注").submitLabel(.done)
                }
                ActionButton(title: busy ? "正在保存…" : "保存色号", icon: "bookmark.fill", disabled: busy) {
                    persist(reading)
                }
                Button("重新取景") { startAgain(comparing: reference) }.frame(maxWidth: .infinity, minHeight: 42).disabled(busy)
            }
        } else if !issue.isEmpty {
            if case .capture(let pair) = input {
                Button("仅保留原始照片") { keepOriginals(pair) }.disabled(busy)
            }
            Button("返回取景") { startAgain(comparing: reference) }.disabled(busy)
        }
    }

    private var demoLight: Bool? {
        switch input {
        case .demo(let warm, _): return warm
        case .saved(let record): return record.demoWarmLight
        default: return nil
        }
    }

    private var comparableSources: Bool {
        guard let reference else { return false }
        switch input {
        case .demo(_, let mode): return reference.isDemo && mode == reference.isStable
        case .capture(let pair): return !reference.isDemo && pair.isStable == reference.isStable && pair.device == reference.device && pair.camera == reference.camera
        case .saved(let record): return record.id != reference.id && record.isStable == reference.isStable && record.isDemo == reference.isDemo && record.device == reference.device && record.camera == reference.camera
        case nil: return false
        }
    }

    private var library: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("取色记录").font(.system(.largeTitle, design: .serif, weight: .semibold))
                    if records.isEmpty {
                        PaperCard {
                            Text("还没有保存的色号。").font(.headline)
                            Button("去取色") { tab = 0 }
                        }
                    }
                    ForEach(records, id: \.id) { item in
                        Button { selected = item } label: {
                            PaperCard {
                                HStack(spacing: 12) {
                                    if let m = item.latestMeasurement { ColorChip(reading: m.reading) }
                                    else { Image(systemName: "camera.aperture").foregroundStyle(Palette.teal) }
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.latestMeasurement?.targetName ?? (item.isDemo ? "模拟样本" : "照片 · 尚未取色"))
                                            .font(.headline)
                                        if let m = item.latestMeasurement {
                                            Text([m.reading.hex, m.reading.methodTitle, m.lighting, item.isDemo ? "模拟" : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                                                .font(.subheadline)
                                        }
                                        Text(item.createdAt.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption).foregroundStyle(Palette.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.footnote)
                                }
                            }
                        }.buttonStyle(.plain).disabled(busy)
                    }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }.background(Palette.paper.ignoresSafeArea()).foregroundStyle(Palette.ink)
        }
    }

    private func updateCamera() {
        guard cameraRequested else { return }
        if tab == 0 && phase == .active && input == nil && selected == nil && reference?.isDemo != true { camera.start() }
        else { camera.stop() }
    }

    private func capture() {
        guard !busy else { return }
        busy = true
        camera.capturePair(stable: stable) { result in
            busy = false
            switch result {
            case .success(let pair): prepare(.capture(pair))
            case .failure(let error): errorText = error.localizedDescription
            }
        }
    }

    private func startAgain(comparing item: SavedCapture?) {
        sampleID = UUID(); sample = nil; reading = nil; input = nil
        if let item { stable = item.isStable }
        reference = item; stored = nil; issue = ""; lighting = ""; tab = 0
        updateCamera()
    }

    private func prepare(_ source: ColorInput) {
        let id = UUID()
        input = source; sampleID = id; sample = nil; reading = nil; stored = nil; issue = ""
        point = CGPoint(x: 0.5, y: 0.5)
        target = reference?.latestMeasurement?.targetName ?? nextTarget()
        lighting = ""
        if case .demo(let warm, _) = source { lighting = warm ? "暖灯" : "日光" }
        if case .saved(let r) = source { stable = r.isStable }
        if case .saved(let r) = source, let old = r.latestMeasurement {
            target = old.targetName; lighting = old.lighting
            point = CGPoint(x: old.pointX, y: old.pointY)
        }
        updateCamera()
        Task {
            do {
                let prepared = try await Task.detached(priority: .userInitiated) {
                    switch source {
                    case .capture(let pair): return try ObjectColorEstimator.prepare(pair)
                    case .demo(let warm, let stable): return ObjectColorEstimator.demo(warmLight: warm, stable: stable)
                    case .saved(let record):
                        if let warm = record.demoWarmLight { return ObjectColorEstimator.demo(warmLight: warm, stable: record.isStable) }
                        let pair = try CaptureBundleStore.loadPair(record)
                        return try ObjectColorEstimator.prepare(pair)
                    }
                }.value
                guard id == sampleID else { return }
                sample = prepared; choose(point)
            } catch { if id == sampleID { issue = error.localizedDescription } }
        }
    }

    private func choose(_ location: CGPoint) {
        guard !busy, let sample else { return }
        // Changing a saved result creates another explicit reading on that same photo pair.
        if let stored { input = .saved(stored); self.stored = nil }
        let id = UUID()
        sampleID = id; point = location; issue = ""; reading = nil
        Task {
            do {
                let r = try await Task.detached(priority: .userInitiated) { try sample.estimate(at: location) }.value
                if id == sampleID { reading = r }
            } catch { if id == sampleID { issue = error.localizedDescription } }
        }
    }

    private func nextTarget() -> String {
        let taken = Set(records.flatMap { $0.measurements.map(\.targetName) })
        var n = 1
        while taken.contains("物体 \(n)") { n += 1 }
        return "物体 \(n)"
    }

    private func persist(_ r: ObjectColorReading) {
        guard !busy, let source = input else { return }
        busy = true
        let name = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = name.isEmpty ? nextTarget() : name
        let light = lighting, p = point
        Task {
            defer { busy = false }
            do {
                let record = try await Task.detached(priority: .userInitiated) {
                    switch source {
                    case .capture(let pair): return try CaptureBundleStore.save(pair, reading: r, pointX: p.x, pointY: p.y, targetName: title, lighting: light)
                    case .demo(let warm, let stable): return try CaptureBundleStore.saveDemo(warmLight: warm, stable: stable, reading: r, pointX: p.x, pointY: p.y, targetName: title, lighting: light)
                    case .saved(let old): return try CaptureBundleStore.attach(r, to: old, pointX: p.x, pointY: p.y, targetName: title, lighting: light)
                    }
                }.value
                stored = record; input = .saved(record); reload()
            } catch { errorText = error.localizedDescription }
        }
    }

    private func keepOriginals(_ pair: CameraPair) {
        guard !busy else { return }; busy = true
        Task {
            defer { busy = false }
            do {
                let item = try await Task.detached(priority: .userInitiated) { try CaptureBundleStore.save(pair) }.value
                reload(); startAgain(comparing: nil); tab = 1; selected = item
            } catch { errorText = error.localizedDescription }
        }
    }

    private func reload() {
        do { records = try CaptureBundleStore.list() }
        catch { errorText = error.localizedDescription }
    }
}

import SwiftUI

extension ObjectColorReading {
    var displayColor: Color { Color(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255) }
    var rgbText: String { "RGB  \(red), \(green), \(blue)" }
    var methodTitle: String {
        if isStable { return "三帧估色" }
        return isPaired ? "双拍估色" : "单张照片参考色"
    }
}

struct ColorChip: View {
    let reading: ObjectColorReading
    var size: CGFloat = 46
    var body: some View {
        RoundedRectangle(cornerRadius: 11).fill(reading.displayColor)
            .overlay { RoundedRectangle(cornerRadius: 11).stroke(.primary.opacity(0.12), lineWidth: 1) }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct ColorReadout: View {
    let reading: ObjectColorReading
    @State private var copied: String?
    var body: some View {
        PaperCard {
            HStack(spacing: 14) {
                ColorChip(reading: reading, size: 66)
                VStack(alignment: .leading, spacing: 5) {
                    Text(reading.hex).font(.system(.title, design: .monospaced, weight: .semibold))
                        .accessibilityIdentifier("color-hex")
                    Text(reading.rgbText).font(.system(.subheadline, design: .monospaced))
                }
                Spacer(minLength: 0)
                Button {
                    UIPasteboard.general.string = "\(reading.hex)   \(reading.rgbText)"
                    copied = reading.hex
                } label: {
                    Image(systemName: copied == reading.hex ? "checkmark" : "doc.on.doc").frame(width: 42, height: 44)
                }.accessibilityLabel("复制 HEX 和 RGB")
            }
            Label(reading.methodTitle, systemImage: reading.isPaired ? "circle.lefthalf.filled" : "exclamationmark.circle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(reading.isPaired ? Palette.teal : Color(red: 0.63, green: 0.28, blue: 0.08))
            if !reading.note.isEmpty { Text(reading.note).font(.footnote).foregroundStyle(Palette.secondary) }
            if let data = reading.torchDiagnostics {
                DisclosureGroup("查看取样质量") {
                    VStack(spacing: 8) {
                        if let v = data.contribution { fraction("手机补光占亮帧亮度", v) }
                        if let v = data.ambientDrift { fraction("环境光变化占亮帧峰值", v) }
                        if let v = data.retained { fraction("保留的取样像素", v) }
                    }.padding(.top, 8)
                }.font(.footnote)
            }
        }
    }
    private func fraction(_ title: String, _ value: Double) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value, format: .percent.precision(.fractionLength(1))).monospacedDigit()
        }
    }
}

struct SamplePicker: View {
    let image: CGImage
    let point: CGPoint
    let choose: (CGPoint) -> Void
    var body: some View {
        GeometryReader { bounds in
            let zoom = min(bounds.size.width / CGFloat(image.width), bounds.size.height / CGFloat(image.height))
            let size = CGSize(width: CGFloat(image.width)*zoom, height: CGFloat(image.height)*zoom)
            ZStack {
                Color(white: 0.12)
                ZStack(alignment: .topLeading) {
                    Image(decorative: image, scale: 1).resizable().frame(width: size.width, height: size.height)
                    let box = max(12, min(size.width, size.height) * 0.04)
                    RoundedRectangle(cornerRadius: 2)
                        .strokeBorder(.black.opacity(0.8), lineWidth: 4)
                        .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(.white, lineWidth: 1.5) }
                        .frame(width: box, height: box)
                        .position(x: point.x * size.width, y: point.y * size.height)
                        .allowsHitTesting(false)
                }
                .frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { tap in
                    choose(CGPoint(x: min(1, max(0, tap.location.x / size.width)),
                                   y: min(1, max(0, tap.location.y / size.height))))
                })
            }
            .clipShape(RoundedRectangle(cornerRadius: 16))
        }
        .frame(height: 225)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("点选照片取色位置")
        .accessibilityIdentifier("sample-photo")
        .accessibilityValue("横向 \(Int(point.x*100))%，纵向 \(Int(point.y*100))%")
        .accessibilityAction(named: "向左移动") { choose(CGPoint(x: max(0,point.x-0.05), y: point.y)) }
        .accessibilityAction(named: "向右移动") { choose(CGPoint(x: min(1,point.x+0.05), y: point.y)) }
        .accessibilityAction(named: "向上移动") { choose(CGPoint(x: point.x, y: max(0,point.y-0.05))) }
        .accessibilityAction(named: "向下移动") { choose(CGPoint(x: point.x, y: min(1,point.y+0.05))) }
    }
}

struct RepeatComparison: View {
    let reading: ObjectColorReading
    let previous: StoredColorMeasurement
    var body: some View {
        PaperCard {
            Label("与上次同一处比较", systemImage: "square.on.square").font(.headline)
            HStack {
                ColorChip(reading: previous.reading, size: 32)
                Text(previous.reading.hex).font(.system(.subheadline, design: .monospaced))
                if !previous.lighting.isEmpty { Text(previous.lighting).font(.caption).foregroundStyle(Palette.secondary) }
            }
            if reading.isPaired && previous.reading.isPaired && reading.method == previous.reading.method && reading.version == previous.reading.version {
                let a = reading.red - previous.reading.red
                let b = reading.green - previous.reading.green
                let c = reading.blue - previous.reading.blue
                Text("R \(signed(a))     G \(signed(b))     B \(signed(c))")
                    .font(.system(.body, design: .monospaced, weight: .semibold))
                Text("最大通道差 \(max(abs(a), abs(b), abs(c))) / 255。数值越小，两次输出越接近。")
                    .font(.footnote).foregroundStyle(Palette.secondary)
            } else {
                Text("重复性比较需要两次有效的同模式估色。请避开反光，固定手机再测一次。")
                    .font(.footnote)
            }
        }
    }
    private func signed(_ n: Int) -> String { n > 0 ? "+\(n)" : String(n) }
}

// The first independent capture is a display-only reference. No history is
// passed to the estimator or used to adjust subsequent RGB values.
struct ReadingSeries: View {
    let current: StoredColorMeasurement
    let comparisons: [ColorComparison]

    var body: some View {
        if comparisons.count >= 2 {
            let series = comparisons.reversed().map(\.measurement) + [current]
            let baseline = series[0].reading
            PaperCard {
                Label("同一处 · \(series.count) 次有效拍摄", systemImage: "chart.bar").font(.headline)
                Text("右侧数字为本次与首拍的最大通道差。").font(.footnote).foregroundStyle(Palette.secondary)
                ForEach(Array(series.enumerated()), id: \.element.id) { i, sample in
                    let r = sample.reading
                    let delta = max(abs(r.red-baseline.red), abs(r.green-baseline.green), abs(r.blue-baseline.blue))
                    HStack(spacing: 8) {
                        ColorChip(reading: r, size: 26)
                        Text(sample.lighting.isEmpty ? "第 \(i+1) 次" : sample.lighting)
                        Spacer(minLength: 4)
                        Text(r.hex).monospaced()
                        Text(i == 0 ? "首拍" : "\(delta)").monospacedDigit().frame(minWidth: 36, alignment: .trailing)
                    }.font(.footnote)
                }
            }
        }
    }
}

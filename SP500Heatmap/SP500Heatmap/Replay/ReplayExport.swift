import SwiftUI
import AVFoundation
import UIKit

// MARK: Формат и задание на рендер

enum ReplayVideoFormat: String, CaseIterable, Identifiable {
    case vertical, square
    var id: String { rawValue }
    /// Размер кадра в пунктах; ImageRenderer рисует с масштабом 3 → 1080 пикселей по ширине.
    var points: CGSize { self == .vertical ? CGSize(width: 360, height: 640) : CGSize(width: 360, height: 360) }
    var pixels: CGSize { CGSize(width: points.width * 3, height: points.height * 3) }
    var headerHeight: CGFloat { self == .vertical ? 74 : 54 }
    var footerHeight: CGFloat { self == .vertical ? 92 : 44 }
    var mapSize: CGSize {
        CGSize(width: points.width - 16, height: points.height - headerHeight - footerHeight)
    }
    var titleKey: String { self == .vertical ? "Vertical 9:16" : "Square 1:1" }
}

struct ReplayExportJob {
    let data: ReplayData
    let universe: ReplayUniverse
    let captions: [ReplayMath.Caption]
    let reasons: [String: String]
    let title: String
    let rangeText: String
    let cap: Double
    let capsByTicker: [String: Double]

    func average(of values: [Double]) -> Double? {
        var sum = 0.0, weight = 0.0
        for (i, v) in values.enumerated() where !v.isNaN && i < data.tickers.count {
            let w = max(capsByTicker[data.tickers[i]] ?? 0, 0); sum += v * w; weight += w
        }
        return weight > 0 ? sum / weight : nil
    }

    func layout(for format: ReplayVideoFormat) -> ReplayLayout {
        ReplayLayout.build(tickers: data.tickers, caps: universe.caps,
                           sectors: universe.sectors.merging(data.sectors) { mine, _ in mine }, size: format.mapSize)
    }
}

// MARK: Кадр видео

struct ReplayFrameCard: View {
    let job: ReplayExportJob
    let layout: ReplayLayout
    let format: ReplayVideoFormat
    let position: Double
    let progress: Double

    var body: some View {
        let values = job.data.values(at: position)
        let lines = ReplayModel.lines(captions: job.captions, reasons: job.reasons, position: position,
                                      frameCount: job.data.frameCount)
        let avg = job.average(of: values)
        let idx = min(max(Int(position.rounded()), 0), job.data.dates.count - 1)
        let date = localizedShortDate(job.data.dates[idx]) ?? job.data.dates[idx]
        let vertical = format == .vertical

        VStack(spacing: 0) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: job.title)
                        .font(Theme.serif(vertical ? .title : .title2)).foregroundColor(Theme.text)
                        .lineLimit(1).minimumScaleFactor(0.5)
                    Text(verbatim: vertical ? job.rangeText : date)
                        .font(Theme.ui(.footnote)).foregroundColor(Theme.muted)
                }
                Spacer(minLength: 8)
                if let avg {
                    Text(verbatim: ReplayMath.signedPercent(avg, locale: AppLanguage.locale))
                        .font(Theme.ui(vertical ? .title2 : .title3, weight: .medium))
                        .foregroundColor(Theme.changeColor(avg))
                }
            }
            .padding(.horizontal, 14)
            .frame(height: format.headerHeight)

            ReplayMapCanvas(layout: layout, values: values, cap: job.cap, highlight: Set(lines.map(\.ticker)))
                .frame(width: format.mapSize.width, height: format.mapSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .top) { ReplayCaptionRibbon(lines: lines).padding(.top, 8) }

            VStack(spacing: vertical ? 10 : 6) {
                if vertical {
                    HStack {
                        Text(verbatim: date).font(Theme.serif(.title2)).foregroundColor(Theme.text)
                        Spacer()
                    }
                }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.chip)
                        Capsule().fill(Theme.gold).frame(width: g.size.width * min(1, max(0, progress)))
                    }
                }
                .frame(height: 3)
                HStack(spacing: 6) {
                    Image("ReplayLogo").resizable().frame(width: 18, height: 18)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    Text(verbatim: "SP500 Heatmap: World Markets — App Store")
                        .font(.system(size: 10, weight: .medium)).foregroundColor(Theme.muted)
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Spacer()
                }
            }
            .padding(.horizontal, 14)
            .frame(height: format.footerHeight)
        }
        .frame(width: format.points.width, height: format.points.height)
        .background(Theme.bg)
        .environment(\.colorScheme, .dark)
    }
}

// MARK: Запись MP4

enum ReplayVideoError: Error { case writer, render }

@MainActor
enum ReplayVideoWriter {
    static let fps = 30

    /// Рисует кадры через ImageRenderer и пишет H.264 MP4 (AVAssetWriter). Отмена — `Task.cancel()`.
    static func render(job: ReplayExportJob, format: ReplayVideoFormat, seconds: Int,
                       progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SP500 Replay.mp4")
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let w = Int(format.pixels.width), h = Int(format.pixels.height)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 6_000_000,
                                              AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
        ])
        guard writer.canAdd(input) else { throw ReplayVideoError.writer }
        writer.add(input)
        guard writer.startWriting() else { throw ReplayVideoError.writer }
        writer.startSession(atSourceTime: .zero)

        func abort() { writer.cancelWriting(); try? FileManager.default.removeItem(at: url) }

        let layout = job.layout(for: format)
        let total = seconds * fps
        let hold = fps / 2                    // последние полсекунды — итоговый кадр
        let last = Double(job.data.frameCount - 1)
        let locale = AppLanguage.locale
        let rtl: LayoutDirection = AppLanguage.isRightToLeft ? .rightToLeft : .leftToRight

        for f in 0..<total {
            if Task.isCancelled { abort(); throw CancellationError() }
            let u = min(1, Double(f) / Double(max(1, total - 1 - hold)))
            let card = ReplayFrameCard(job: job, layout: layout, format: format, position: u * last, progress: u)
                .environment(\.locale, locale).environment(\.layoutDirection, rtl)
            let renderer = ImageRenderer(content: card)
            renderer.scale = 3
            guard let image = renderer.cgImage else { abort(); throw ReplayVideoError.render }

            while !input.isReadyForMoreMediaData {
                if Task.isCancelled { abort(); throw CancellationError() }
                try await Task.sleep(for: .milliseconds(8))
            }
            guard let pool = adaptor.pixelBufferPool else { abort(); throw ReplayVideoError.writer }
            var pb: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
            guard let buffer = pb else { abort(); throw ReplayVideoError.writer }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8,
                                   bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: CMTimeScale(fps))) else {
                abort(); throw ReplayVideoError.writer
            }
            progress(Double(f + 1) / Double(total))
            await Task.yield()
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { abort(); throw ReplayVideoError.writer }
        return url
    }
}

// MARK: Экран «Сохранить видео»

private struct SharedVideo: Identifiable { let id = UUID(); let url: URL }

private struct ReplayActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

@MainActor
final class ReplayExportController: ObservableObject {
    @Published var progress = 0.0
    @Published var isRendering = false
    @Published var failed = false
    @Published fileprivate var shared: SharedVideo?
    private var task: Task<Void, Never>?

    func start(job: ReplayExportJob, format: ReplayVideoFormat, seconds: Int) {
        guard !isRendering else { return }
        isRendering = true; failed = false; progress = 0
        task = Task { [weak self] in
            do {
                let t0 = Date()
                let url = try await ReplayVideoWriter.render(job: job, format: format, seconds: seconds) { p in self?.progress = p }
                #if DEBUG
                print("REPLAY_EXPORT_DONE \(url.path) in \(Date().timeIntervalSince(t0)) s")
                #endif
                self?.isRendering = false
                self?.shared = SharedVideo(url: url)
            } catch is CancellationError {
                self?.isRendering = false
            } catch {
                self?.isRendering = false
                self?.failed = true
            }
        }
    }

    func cancel() { task?.cancel() }
}

struct ReplayExportSheet: View {
    let job: ReplayExportJob
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = ReplayExportController()
    @State private var format: ReplayVideoFormat = .vertical
    @State private var seconds: Int

    init(job: ReplayExportJob) {
        self.job = job
        _seconds = State(initialValue: ReplayMath.defaultVideoSeconds(frameCount: job.data.frameCount))
    }

    private static let lengths = [10, 15, 20, 30]

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Format", tableName: "Replay").font(Theme.ui(.footnote)).foregroundColor(Theme.muted)
                    Picker(selection: $format) {
                        ForEach(ReplayVideoFormat.allCases) { f in Text(LocalizedStringKey(f.titleKey), tableName: "Replay").tag(f) }
                    } label: { Text("Format", tableName: "Replay") }
                    .pickerStyle(.segmented)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Length", tableName: "Replay").font(Theme.ui(.footnote)).foregroundColor(Theme.muted)
                    Picker(selection: $seconds) {
                        ForEach(Self.lengths, id: \.self) { s in
                            Text(Duration.seconds(s), format: .units(allowed: [.seconds], width: .narrow)).tag(s)
                        }
                    } label: { Text("Length", tableName: "Replay") }
                    .pickerStyle(.segmented)
                }
                .disabled(controller.isRendering)
                if controller.isRendering {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Rendering video…", tableName: "Replay").font(Theme.ui(.subheadline)).foregroundColor(Theme.text)
                        ProgressView(value: controller.progress).tint(Theme.gold)
                        Button { controller.cancel() } label: { Text("Cancel", tableName: "Replay") }
                            .buttonStyle(OutlinedButtonStyle())
                    }
                } else {
                    if controller.failed {
                        Text("Video could not be saved.", tableName: "Replay")
                            .font(Theme.ui(.footnote)).foregroundColor(Theme.danger)
                    }
                    Button { controller.start(job: job, format: format, seconds: seconds) } label: {
                        Text("Save video", tableName: "Replay").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(OutlinedButtonStyle())
                }
                Spacer()
            }
            .padding()
            .themeScreen()
            .navigationTitle(Text("Save video", tableName: "Replay"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { controller.cancel(); dismiss() } label: { Text("Close", tableName: "Replay") }.tint(Theme.gold)
                }
            }
            .sheet(item: $controller.shared) { item in
                ReplayActivityView(items: [item.url]).presentationDetents([.medium, .large])
            }
        }
        #if DEBUG
        .onAppear {
            if UserDefaults.standard.bool(forKey: "replayExport") {
                format = UserDefaults.standard.string(forKey: "replayFormat").flatMap(ReplayVideoFormat.init) ?? .vertical
                seconds = 10
                controller.start(job: job, format: format, seconds: seconds)
            }
        }
        #endif
        .interactiveDismissDisabled(controller.isRendering)
        .preferredColorScheme(.dark)
    }
}

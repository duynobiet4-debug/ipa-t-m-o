import UIKit
import AVKit
import AVFoundation
import CoreVideo
import CoreMedia

class ViewController: UIViewController, AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {

    // MARK: - UI Elements
    private let fpsLabel = UILabel()
    private let toggleSwitch = UISwitch()
    private let statusLabel = UILabel()
    private let pipButton = UIButton(type: .system)
    private let crosshairView = CrosshairOverlayView()

    // MARK: - FPS Measurement
    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private var frameCount: Int = 0
    private var currentFPS: Int = 60

    // MARK: - PiP (Picture in Picture)
    private let sampleDisplayLayer = AVSampleBufferDisplayLayer()
    private var pipController: AVPictureInPictureController?
    private var pipRenderTimer: DispatchSourceTimer?
    private var isCrosshairEnabled = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        setupAudioSession()
        setupUI()
        setupPiP()
        startFPSMonitor()
    }

    // Cho phép PiP chạy nền mà không tắt tiếng game khác
    private func setupAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            print("Lỗi AudioSession: \(error)")
        }
    }

    private func setupUI() {
        // Label FPS
        fpsLabel.font = .monospacedDigitSystemFont(ofSize: 42, weight: .bold)
        fpsLabel.textColor = .systemGreen
        fpsLabel.textAlignment = .center
        fpsLabel.text = "FPS: --"

        // Nút ON / OFF tâm ảo
        statusLabel.text = "Bật / Tắt Tâm Ảo"
        statusLabel.font = .systemFont(ofSize: 18, weight: .medium)

        toggleSwitch.isOn = false
        toggleSwitch.addTarget(self, action: #selector(didToggleCrosshair(_:)), for: .valueChanged)

        let switchRow = UIStackView(arrangedSubviews: [statusLabel, toggleSwitch])
        switchRow.axis = .horizontal
        switchRow.spacing = 16
        switchRow.alignment = .center

        // Nút bật chế độ nổi ngoài màn hình (PiP)
        pipButton.setTitle("Bật cửa sổ nổi (PiP) khi rời app", for: .normal)
        pipButton.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        pipButton.backgroundColor = .systemBlue
        pipButton.setTitleColor(.white, for: .normal)
        pipButton.layer.cornerRadius = 12
        pipButton.contentEdgeInsets = UIEdgeInsets(top: 12, left: 20, bottom: 12, right: 20)
        pipButton.addTarget(self, action: #selector(startPiPTapped), for: .touchUpInside)

        let noteLabel = UILabel()
        noteLabel.text = "Lưu ý iOS: Không có Jailbreak, cửa sổ nổi PiP chỉ có thể nằm ở góc màn hình (không cố định được ở tâm giữa khi sang app khác)."
        noteLabel.font = .systemFont(ofSize: 12)
        noteLabel.textColor = .secondaryLabel
        noteLabel.numberOfLines = 0
        noteLabel.textAlignment = .center

        let mainStack = UIStackView(arrangedSubviews: [fpsLabel, switchRow, pipButton, noteLabel])
        mainStack.axis = .vertical
        mainStack.spacing = 24
        mainStack.alignment = .center
        mainStack.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(mainStack)
        NSLayoutConstraint.activate([
            mainStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            mainStack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            mainStack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
            mainStack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24)
        ])

        // Tâm ảo ở giữa màn hình trong app (xuyên cảm ứng)
        crosshairView.frame = view.bounds
        crosshairView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        crosshairView.isHidden = true
        crosshairView.isUserInteractionEnabled = false
        view.addSubview(crosshairView)
    }

    // MARK: - Đo FPS bằng CADisplayLink
    private func startFPSMonitor() {
        displayLink = CADisplayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        if #available(iOS 15.0, *) {
            displayLink?.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 120, preferred: 120)
        }
        displayLink?.add(to: .main, forMode: .common)
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        if lastTimestamp == 0 {
            lastTimestamp = link.timestamp
            return
        }
        frameCount += 1
        let elapsed = link.timestamp - lastTimestamp
        if elapsed >= 0.5 {
            currentFPS = Int(round(Double(frameCount) / elapsed))
            fpsLabel.text = "FPS: \(currentFPS)"
            fpsLabel.textColor = currentFPS >= 55 ? .systemGreen : (currentFPS >= 30 ? .systemOrange : .systemRed)
            frameCount = 0
            lastTimestamp = link.timestamp
        }
    }

    // MARK: - Bật tắt Tâm ảo
    @objc private func didToggleCrosshair(_ sender: UISwitch) {
        isCrosshairEnabled = sender.isOn
        crosshairView.isHidden = !isCrosshairEnabled
        renderAndEnqueuePiPFrame()
    }

    // MARK: - Setup PiP để giữ hiển thị khi rời app
    private func setupPiP() {
        // Layer ẩn dùng để cấp khung hình cho hệ thống PiP
        sampleDisplayLayer.frame = CGRect(x: 0, y: 0, width: 160, height: 100)
        sampleDisplayLayer.videoGravity = .resizeAspect
        view.layer.insertSublayer(sampleDisplayLayer, at: 0)

        guard AVPictureInPictureController.isPictureInPictureSupported() else {
            pipButton.isEnabled = false
            pipButton.setTitle("Thiết bị không hỗ trợ PiP", for: .disabled)
            return
        }

        let contentSource = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: sampleDisplayLayer,
            playbackDelegate: self
        )
        pipController = AVPictureInPictureController(contentSource: contentSource)
        pipController?.delegate = self
        pipController?.requiresLinearPlayback = true
        pipController?.canStartPictureInPictureAutomaticallyFromInline = true

        // Vẽ frame liên tục vào PiP
        startPiPRenderLoop()
    }

    @objc private func startPiPTapped() {
        guard let pip = pipController else { return }
        if pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
        } else {
            renderAndEnqueuePiPFrame()
            pip.startPictureInPicture()
        }
    }

    private func startPiPRenderLoop() {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            self?.renderAndEnqueuePiPFrame()
        }
        timer.resume()
        pipRenderTimer = timer
    }

    private func renderAndEnqueuePiPFrame() {
        let size = CGSize(width: 240, height: 140)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            let rect = CGRect(origin: .zero, size: size)
            UIColor.black.setFill()
            ctx.fill(rect)

            // Vẽ chữ FPS trong cửa sổ PiP
            let fpsText = "FPS: \(currentFPS)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 28, weight: .bold),
                .foregroundColor: UIColor.systemGreen
            ]
            fpsText.draw(at: CGPoint(x: 16, y: 14), withAttributes: attrs)

            // Vẽ tâm ảo mini trong PiP nếu đang ON
            if isCrosshairEnabled {
                let cx = size.width / 2
                let cy = size.height * 0.65
                let cg = ctx.cgContext
                cg.setStrokeColor(UIColor.red.cgColor)
                cg.setLineWidth(3)
                cg.move(to: CGPoint(x: cx - 18, y: cy))
                cg.addLine(to: CGPoint(x: cx + 18, y: cy))
                cg.move(to: CGPoint(x: cx, y: cy - 18))
                cg.addLine(to: CGPoint(x: cx, y: cy + 18))
                cg.strokePath()
            } else {
                let offText = "Tâm: OFF" as NSString
                offText.draw(at: CGPoint(x: 16, y: 65), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 20),
                    .foregroundColor: UIColor.lightGray
                ])
            }
        }

        if let buffer = makeSampleBuffer(from: image) {
            if sampleDisplayLayer.status == .failed {
                sampleDisplayLayer.flush()
            }
            sampleDisplayLayer.enqueue(buffer)
        }
    }

    private func makeSampleBuffer(from image: UIImage) -> CMSampleBuffer? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height

        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:]
        ]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pixelBuffer)
        guard let pb = pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(pb, [])
        let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pb),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        )
        context?.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        CVPixelBufferUnlockBaseAddress(pb, [])

        var formatDesc: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pb, formatDescriptionOut: &formatDesc)
        guard let desc = formatDesc else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pb,
            formatDescription: desc,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )

        if let sb = sampleBuffer,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleBufferAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sampleBuffer
    }

    // MARK: - AVPictureInPictureSampleBufferPlaybackDelegate
    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {}

    func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        return CMTimeRange(start: .zero, duration: CMTime(seconds: 86400, preferredTimescale: 600))
    }

    func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        return false
    }

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}

    func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, skipByInterval skipInterval: CMTime, completion completionHandler: @escaping () -> Void) {
        completionHandler()
    }
}

// MARK: - View vẽ Tâm ảo sắc nét
class CrosshairOverlayView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let cx = rect.midX
        let cy = rect.midY
        let armLength: CGFloat = 12
        let gap: CGFloat = 4

        ctx.setStrokeColor(UIColor.red.cgColor)
        ctx.setLineWidth(2.0)

        // 4 vạch chữ thập
        ctx.move(to: CGPoint(x: cx - gap - armLength, y: cy))
        ctx.addLine(to: CGPoint(x: cx - gap, y: cy))
        ctx.move(to: CGPoint(x: cx + gap, y: cy))
        ctx.addLine(to: CGPoint(x: cx + gap + armLength, y: cy))
        ctx.move(to: CGPoint(x: cx, y: cy - gap - armLength))
        ctx.addLine(to: CGPoint(x: cx, y: cy - gap))
        ctx.move(to: CGPoint(x: cx, y: cy + gap))
        ctx.addLine(to: CGPoint(x: cx, y: cy + gap + armLength))
        ctx.strokePath()

        // Chấm đỏ ở tâm
        ctx.setFillColor(UIColor.green.cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - 1.5, y: cy - 1.5, width: 3, height: 3))
    }
}

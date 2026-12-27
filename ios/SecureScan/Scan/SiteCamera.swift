//
//  SiteCamera.swift
//  SecureScan
//
//  The walk-through's camera, for any iPhone (no LiDAR, no ARKit): stays open
//  between shots, so a run of meter readings is shutter, number, Save, and the
//  camera is already live again. The volume buttons take the photo too (wet
//  hands, gloves). 0.5x / 1x and the torch work as in the Camera app.
//

import SwiftUI
import UIKit
import AVFoundation
import AVKit

final class SiteCamera: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    let session = AVCaptureSession()

    @Published private(set) var running = false
    @Published private(set) var problem: String?
    @Published private(set) var hasUltraWide = false
    @Published private(set) var hasTorch = false
    @Published private(set) var ultra = false
    @Published private(set) var torch = false
    /// A photo is being taken (the shutter waits for it).
    @Published private(set) var busy = false

    private let output = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "com.secureworkswa.securescan.sitecamera")
    private var device: AVCaptureDevice?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var configured = false
    /// The zoom factor that is "1x": the ultra-wide camera is the start of the range on dual / triple cameras.
    private var oneX: CGFloat = 1
    private var done: ((Data?) -> Void)?
    private var observer: NSObjectProtocol?

    static var simulated: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    override init() {
        super.init()
        // The camera service can restart (media services reset): start again instead of a frozen picture.
        observer = NotificationCenter.default.addObserver(forName: Notification.Name("AVCaptureSessionRuntimeErrorNotification"), object: session, queue: .main) { [weak self] _ in
            self?.start()
        }
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    func start() {
        if Self.simulated { running = true; hasUltraWide = true; return }
        queue.async { [self] in
            if !configured { configure() }
            guard configured else { return }
            if !session.isRunning { session.startRunning() }
            let on = session.isRunning
            DispatchQueue.main.async { self.running = on }
        }
    }

    func stop() {
        guard !Self.simulated else { return }
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
            DispatchQueue.main.async { self.running = false; self.torch = false }
        }
    }

    private func configure() {
        let kinds: [AVCaptureDevice.DeviceType] = [.builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera]
        let found = kinds.lazy.compactMap { AVCaptureDevice.default($0, for: .video, position: .back) }.first
        guard let found, let input = try? AVCaptureDeviceInput(device: found) else {
            DispatchQueue.main.async { self.problem = "The camera isn't available right now." }
            return
        }
        session.beginConfiguration()
        session.automaticallyConfiguresApplicationAudioSession = false      // a voice note may be recording
        session.sessionPreset = .photo
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            DispatchQueue.main.async { self.problem = "The camera isn't available right now." }
            return
        }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        device = found
        let wide = found.constituentDevices.contains { $0.deviceType == .builtInUltraWideCamera }
        oneX = wide ? CGFloat(found.virtualDeviceSwitchOverVideoZoomFactors.first?.doubleValue ?? 1) : 1
        configured = true
        zoom(to: oneX)
        DispatchQueue.main.async {
            self.rotation = AVCaptureDevice.RotationCoordinator(device: found, previewLayer: nil)
            self.hasUltraWide = wide
            self.hasTorch = found.hasTorch
            self.problem = nil
        }
    }

    private func zoom(to factor: CGFloat) {
        guard let device, (try? device.lockForConfiguration()) != nil else { return }
        device.videoZoomFactor = min(max(factor, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
        device.unlockForConfiguration()
    }

    func setUltra(_ on: Bool) {
        ultra = on
        queue.async { [self] in zoom(to: on ? 1 : oneX) }
    }

    func toggleTorch() {
        let on = !torch
        queue.async { [self] in
            guard let device, device.hasTorch, (try? device.lockForConfiguration()) != nil else { return }
            device.torchMode = on ? .on : .off
            device.unlockForConfiguration()
            DispatchQueue.main.async { self.torch = on }
        }
    }

    /// Takes one photo; `finished` is called on the main thread (nil: it failed).
    func capture(_ finished: @escaping (Data?) -> Void) {
        guard running, !busy else { return }
        busy = true
        if Self.simulated {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                self.busy = false
                finished(SiteCameraStandIn.photo().jpegData(compressionQuality: 0.85))
            }
            return
        }
        done = finished
        let angle = rotation?.videoRotationAngleForHorizonLevelCapture ?? 90
        queue.async { [self] in
            guard session.isRunning, let c = output.connection(with: .video), c.isActive else {
                DispatchQueue.main.async { self.finish(nil) }
                return
            }
            if c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
            let s = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
            s.photoQualityPrioritization = .balanced
            output.capturePhoto(with: s, delegate: self)
        }
    }

    private func finish(_ data: Data?) {
        busy = false
        let d = done
        done = nil
        d?(data)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = error == nil ? photo.fileDataRepresentation() : nil
        DispatchQueue.main.async { self.finish(data) }
    }
}

/// The live picture. The volume buttons (and the Camera Control button) press the shutter.
struct SiteCameraPreview: UIViewRepresentable {
    let camera: SiteCamera
    let onHardwareShutter: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var fire: (() -> Void)? }

    func makeUIView(context: Context) -> UltraWidePreview.PreviewView {
        let v = UltraWidePreview.PreviewView()
        v.preview.session = camera.session
        v.preview.videoGravity = .resizeAspectFill
        if #available(iOS 17.2, *) {
            let c = context.coordinator
            v.addInteraction(AVCaptureEventInteraction { event in
                if event.phase == .ended { c.fire?() }
            })
        }
        return v
    }

    func updateUIView(_ v: UltraWidePreview.PreviewView, context: Context) { context.coordinator.fire = onHardwareShutter }
}

/// The simulator has no camera: a drawn wall with a meter on it, so the screens can be clicked through.
enum SiteCameraStandIn {
    static func photo(reading: String = "42") -> UIImage {
        let size = CGSize(width: 900, height: 1200)
        let f = UIGraphicsImageRendererFormat.default()
        f.scale = 1
        return UIGraphicsImageRenderer(size: size, format: f).image { ctx in
            let c = ctx.cgContext
            func fill(_ r: CGRect, _ rgb: UInt32) {
                c.setFillColor(UIColor(Color(hex: rgb)).cgColor)
                c.fill(r)
            }
            fill(CGRect(origin: .zero, size: size), 0xCFC8BC)
            fill(CGRect(x: 0, y: 900, width: 900, height: 80), 0xEFEDE8)
            fill(CGRect(x: 0, y: 980, width: 900, height: 220), 0x7B6A58)
            c.setFillColor(UIColor(Color(hex: 0x8FA9BD)).withAlphaComponent(0.45).cgColor)
            c.fillEllipse(in: CGRect(x: 180, y: 520, width: 620, height: 520))
            let body = UIBezierPath(roundedRect: CGRect(x: 330, y: 420, width: 240, height: 440), cornerRadius: 34)
            c.setFillColor(UIColor(Color(hex: 0xF2B01E)).cgColor)
            c.addPath(body.cgPath)
            c.fillPath()
            fill(CGRect(x: 362, y: 460, width: 176, height: 120), 0xC9D6B8)
            let text = NSAttributedString(string: reading, attributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: 88, weight: .bold), .foregroundColor: UIColor(Color(hex: 0x1D2A1A)),
            ])
            let s = text.size()
            text.draw(at: CGPoint(x: 450 - s.width / 2, y: 520 - s.height / 2))
        }
    }
}

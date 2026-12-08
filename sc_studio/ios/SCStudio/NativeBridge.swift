import AVFoundation
import CoreMedia
import Foundation
import UIKit

final class NativeBridge {
    static let shared = NativeBridge()

    private let startLock = NSLock()
    private let eventLock = NSLock()
    private var cachedPort: Int = -1
    private var callbacksRegistered = false
    private var pendingEvents: [String] = []
    private var uiListener: ((String) -> Void)?
    private weak var hostViewController: UIViewController?

    private init() {}

    private func registerCallbacksIfNeeded() {
        guard !callbacksRegistered else { return }
        callbacksRegistered = true

        let cbs = IosCallbacks(
            on_ui_event: { jsonPtr in
                guard let jsonPtr else { return }
                let str = String(cString: jsonPtr)
                NativeBridge.shared.onUiEvent(str)
            },
            on_open_folder: { pathPtr in
                let path = pathPtr.map { String(cString: $0) } ?? ""
                NativeBridge.shared.openFolder(path: path)
            },
            on_share_file: { pathPtr in
                guard let pathPtr else { return }
                let path = String(cString: pathPtr)
                NativeBridge.shared.shareFile(path: path)
            },
            on_open_external_url: { urlPtr in
                guard let urlPtr else { return }
                let url = String(cString: urlPtr)
                NativeBridge.shared.openExternalUrl(url)
            },
            on_track_saved: { pathPtr, titlePtr, artistPtr in
                let _ = (pathPtr, titlePtr, artistPtr)
            },
            on_decode_to_wav: { inPtr, outPtr, maxSecs in
                guard let inPtr, let outPtr else { return -1 }
                return NativeBridge.shared.decodeToWav(
                    inputPath: String(cString: inPtr),
                    outputPath: String(cString: outPtr),
                    maxSecs: maxSecs
                )
            }
        )
        scs_ios_set_callbacks(cbs)
    }

    func ensureStarted() -> Int {
        startLock.lock()
        defer { startLock.unlock() }

        if cachedPort > 0 { return cachedPort }
        registerCallbacksIfNeeded()

        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? appSupport

        let dataDir = appSupport.appendingPathComponent("SoundCloudStudio", isDirectory: true)
        let musicDir = docs.appendingPathComponent("SoundCloud_Dinleme_Arsivi", isDirectory: true)
        let downloadsDir = docs.appendingPathComponent("my_tracks", isDirectory: true)

        try? fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: musicDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: downloadsDir, withIntermediateDirectories: true)

        let port = Int(
            scs_ios_start_server(
                dataDir.path,
                musicDir.path,
                downloadsDir.path
            )
        )
        if port > 0 {
            cachedPort = port
        }
        return port
    }

    func attachController(_ vc: UIViewController, listener: @escaping (String) -> Void) {
        eventLock.lock()
        hostViewController = vc
        uiListener = listener
        let backlog = pendingEvents
        pendingEvents.removeAll()
        eventLock.unlock()

        for ev in backlog {
            DispatchQueue.main.async {
                listener(ev)
            }
        }
    }

    func detachController(_ vc: UIViewController) {
        eventLock.lock()
        if hostViewController === vc {
            hostViewController = nil
            uiListener = nil
        }
        eventLock.unlock()
    }

    private func onUiEvent(_ json: String) {
        eventLock.lock()
        let listener = uiListener
        if listener == nil {
            if pendingEvents.count > 64 {
                pendingEvents.removeFirst()
            }
            pendingEvents.append(json)
        }
        eventLock.unlock()

        guard let listener else { return }
        DispatchQueue.main.async {
            listener(json)
        }
    }

    private func takeRustString(_ ptr: UnsafeMutablePointer<CChar>?) -> String {
        guard let ptr else { return "" }
        defer { scs_ios_free_string(ptr) }
        return String(cString: ptr)
    }

    func getScBridgeJs() -> String {
        takeRustString(scs_ios_get_sc_bridge_js())
    }

    func handleScIpc(page: String, body: String) {
        scs_ios_handle_sc_ipc(page, body)
    }

    func updateBrowserState(open: Bool, url: String) {
        scs_ios_update_browser_state(open, url)
    }

    func cancelPendingLogin() {
        scs_ios_cancel_pending_login()
    }

    func saveAccountCookies(
        userId: String,
        username: String,
        avatarUrl: String,
        permalinkUrl: String,
        cookiesJson: String
    ) {
        scs_ios_save_account_cookies(userId, username, avatarUrl, permalinkUrl, cookiesJson)
    }

    func loadAccountSession(userId: String) -> String {
        takeRustString(scs_ios_load_account_session(userId))
    }

    func loadCurrentAccountSession() -> String {
        takeRustString(scs_ios_load_current_account_session())
    }

    func applyAccountAuth(userId: String) -> Bool {
        scs_ios_apply_account_auth(userId)
    }

    func clearAuth() {
        scs_ios_clear_auth()
    }

    func isDownloading() -> Bool {
        scs_ios_is_downloading()
    }

    func getCurrentIdentity() -> String {
        takeRustString(scs_ios_get_current_identity())
    }

    func checkOauthCookie(token: String) {
        scs_ios_check_oauth_cookie(token)
    }

    func validateOauthToken(token: String) -> Int {
        Int(scs_ios_validate_oauth_token(token))
    }

    func openExternalUrl(_ rawUrl: String) {
        DispatchQueue.main.async {
            guard let url = URL(string: rawUrl) else { return }
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
    }

    func openFolder(path: String) {
        DispatchQueue.main.async {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            self.showToast("Dosyalar → iPhone'umda → SC Studio\n(\(path))")
            if let docs {
                var comps = URLComponents(url: docs, resolvingAgainstBaseURL: false)
                comps?.scheme = "shareddocuments"
                if let filesUrl = comps?.url, UIApplication.shared.canOpenURL(filesUrl) {
                    UIApplication.shared.open(filesUrl, options: [:], completionHandler: nil)
                }
            }
        }
    }

    func shareFile(path: String) {
        DispatchQueue.main.async {
            let fileURL = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: fileURL.path),
                  let vc = self.hostViewController else {
                self.showToast("Dosya paylaşılamadı")
                return
            }
            let activity = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
            if let pop = activity.popoverPresentationController {
                pop.sourceView = vc.view
                pop.sourceRect = CGRect(
                    x: vc.view.bounds.midX,
                    y: vc.view.bounds.midY,
                    width: 1,
                    height: 1
                )
                pop.permittedArrowDirections = []
            }
            vc.present(activity, animated: true, completion: nil)
        }
    }

    func showToast(_ message: String) {
        DispatchQueue.main.async {
            guard let parent = self.hostViewController?.view else { return }
            let pill = UILabel()
            pill.text = message
            pill.numberOfLines = 0
            pill.textAlignment = .center
            pill.font = UIFont.systemFont(ofSize: 13, weight: .medium)
            pill.textColor = .white
            pill.backgroundColor = UIColor(white: 0.12, alpha: 0.94)
            pill.layer.cornerRadius = 10
            pill.layer.masksToBounds = true
            pill.layer.borderColor = UIColor(white: 1.0, alpha: 0.14).cgColor
            pill.layer.borderWidth = 1
            pill.translatesAutoresizingMaskIntoConstraints = false
            parent.addSubview(pill)
            NSLayoutConstraint.activate([
                pill.leadingAnchor.constraint(greaterThanOrEqualTo: parent.leadingAnchor, constant: 20),
                pill.trailingAnchor.constraint(lessThanOrEqualTo: parent.trailingAnchor, constant: -20),
                pill.centerXAnchor.constraint(equalTo: parent.centerXAnchor),
                pill.bottomAnchor.constraint(equalTo: parent.safeAreaLayoutGuide.bottomAnchor, constant: -76),
                pill.widthAnchor.constraint(lessThanOrEqualToConstant: 360)
            ])
            pill.alpha = 0
            UIView.animate(withDuration: 0.2, animations: {
                pill.alpha = 1
            }) { _ in
                UIView.animate(withDuration: 0.25, delay: 2.6, options: [], animations: {
                    pill.alpha = 0
                }) { _ in
                    pill.removeFromSuperview()
                }
            }
        }
    }

    /// Fallback audio decoder using Apple's AVAssetReader for formats Symphonia cannot demux directly.
    func decodeToWav(inputPath: String, outputPath: String, maxSecs: Double) -> Int32 {
        let inURL = URL(fileURLWithPath: inputPath)
        let outURL = URL(fileURLWithPath: outputPath)
        let asset = AVURLAsset(url: inURL)
        guard let audioTrack = asset.tracks(withMediaType: .audio).first else {
            return -1
        }
        guard let reader = try? AVAssetReader(asset: asset) else {
            return -2
        }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return -3 }
        reader.add(output)
        guard reader.startReading() else { return -4 }

        FileManager.default.createFile(atPath: outURL.path, contents: Data(), attributes: nil)
        guard let fh = try? FileHandle(forWritingTo: outURL) else {
            reader.cancelReading()
            return -5
        }
        fh.write(Data(count: 44))

        var sampleRate: UInt32 = 44_100
        var channels: UInt16 = 2
        var formatKnown = false
        var totalDataBytes: UInt64 = 0
        var maxDataBytes: UInt64 = UInt64.max

        while reader.status == .reading, let sampleBuffer = output.copyNextSampleBuffer() {
            if !formatKnown {
                if let fmt = CMSampleBufferGetFormatDescription(sampleBuffer),
                   let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fmt) {
                    let sr = UInt32(asbd.pointee.mSampleRate.rounded())
                    if sr >= 8_000 { sampleRate = sr }
                    let ch = UInt16(max(1, Int(asbd.pointee.mChannelsPerFrame)))
                    channels = ch
                }
                if maxSecs > 0 {
                    let bytesPerSec = Double(sampleRate) * Double(channels) * 2.0
                    maxDataBytes = UInt64((bytesPerSec * maxSecs).rounded())
                }
                formatKnown = true
            }

            if let blockBuf = CMSampleBufferGetDataBuffer(sampleBuffer) {
                var length = 0
                var dataPtr: UnsafeMutablePointer<CChar>?
                let status = CMBlockBufferGetDataPointer(
                    blockBuf,
                    atOffset: 0,
                    lengthAtOffsetOut: nil,
                    totalLengthOut: &length,
                    dataPointerOut: &dataPtr
                )
                if status == kCMBlockBufferNoErr, let ptr = dataPtr, length > 0 {
                    let remaining = maxDataBytes > totalDataBytes ? (maxDataBytes - totalDataBytes) : 0
                    let toWrite = min(UInt64(length), remaining)
                    if toWrite > 0 {
                        let data = Data(bytes: ptr, count: Int(toWrite))
                        fh.write(data)
                        totalDataBytes += toWrite
                    }
                    if totalDataBytes >= maxDataBytes {
                        reader.cancelReading()
                        break
                    }
                }
            }
        }

        guard formatKnown, totalDataBytes >= 128, totalDataBytes <= UInt64(UInt32.max - 36) else {
            try? fh.close()
            try? FileManager.default.removeItem(at: outURL)
            return -6
        }

        let dataSize = UInt32(totalDataBytes)
        let riffSize = dataSize + 36
        let byteRate = sampleRate * UInt32(channels) * 2
        let blockAlign = channels * 2

        var header = Data()
        header.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // RIFF
        var v32 = riffSize.littleEndian
        header.append(Data(bytes: &v32, count: 4))
        header.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // WAVE
        header.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // fmt 
        v32 = UInt32(16).littleEndian
        header.append(Data(bytes: &v32, count: 4))
        var v16 = UInt16(1).littleEndian
        header.append(Data(bytes: &v16, count: 2))
        v16 = channels.littleEndian
        header.append(Data(bytes: &v16, count: 2))
        v32 = sampleRate.littleEndian
        header.append(Data(bytes: &v32, count: 4))
        v32 = byteRate.littleEndian
        header.append(Data(bytes: &v32, count: 4))
        v16 = blockAlign.littleEndian
        header.append(Data(bytes: &v16, count: 2))
        v16 = UInt16(16).littleEndian
        header.append(Data(bytes: &v16, count: 2))
        header.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // data
        v32 = dataSize.littleEndian
        header.append(Data(bytes: &v32, count: 4))

        do {
            try fh.seek(toOffset: 0)
            fh.write(header)
            try fh.close()
            return 0
        } catch {
            try? fh.close()
            try? FileManager.default.removeItem(at: outURL)
            return -7
        }
    }
}

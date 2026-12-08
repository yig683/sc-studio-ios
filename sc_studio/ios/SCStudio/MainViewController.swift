import UIKit
import WebKit

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var owner: AnyObject?
    private let handler: (WKScriptMessage) -> Void

    init(owner: AnyObject, handler: @escaping (WKScriptMessage) -> Void) {
        self.owner = owner
        self.handler = handler
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard owner != nil else { return }
        handler(message)
    }
}

private final class PopupViewController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    private let popupWebView: WKWebView
    var webView: WKWebView { popupWebView }
    private let onOpenResetUrl: () -> Void
    private let onDismiss: () -> Void

    private var googleWarnBar: UIView!
    private var notifiedDismiss = false

    init(
        configuration: WKWebViewConfiguration,
        userAgent: String?,
        onOpenResetUrl: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.popupWebView = WKWebView(frame: .zero, configuration: configuration)
        self.onOpenResetUrl = onOpenResetUrl
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
        self.modalPresentationStyle = .fullScreen
        if let ua = userAgent {
            self.popupWebView.customUserAgent = ua
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0x0d / 255.0, green: 0x0d / 255.0, blue: 0x10 / 255.0, alpha: 1.0)

        let topBar = UIView()
        topBar.backgroundColor = UIColor(red: 0x12 / 255.0, green: 0x12 / 255.0, blue: 0x16 / 255.0, alpha: 1.0)
        topBar.translatesAutoresizingMaskIntoConstraints = false

        let titleLbl = UILabel()
        titleLbl.text = "Giriş Penceresi"
        titleLbl.textColor = .white
        titleLbl.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        titleLbl.translatesAutoresizingMaskIntoConstraints = false

        let closeBtn = UIButton(type: .system)
        closeBtn.setTitle("Kapat", for: .normal)
        closeBtn.setTitleColor(UIColor(red: 1.0, green: 0x8a / 255.0, blue: 0x4d / 255.0, alpha: 1.0), for: .normal)
        closeBtn.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .semibold)
        closeBtn.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeBtn.translatesAutoresizingMaskIntoConstraints = false

        topBar.addSubview(titleLbl)
        topBar.addSubview(closeBtn)

        googleWarnBar = UIView()
        googleWarnBar.backgroundColor = UIColor(red: 0x1c / 255.0, green: 0x14 / 255.0, blue: 0x10 / 255.0, alpha: 1.0)
        googleWarnBar.isHidden = true
        googleWarnBar.translatesAutoresizingMaskIntoConstraints = false

        let warnLbl = UILabel()
        warnLbl.text = "Google, uygulama içi tarayıcıda girişi engeller. SoundCloud'da e-posta + şifre kullanın veya şifre belirleyin."
        warnLbl.textColor = UIColor(red: 1.0, green: 0xd0 / 255.0, blue: 0xb8 / 255.0, alpha: 1.0)
        warnLbl.font = UIFont.systemFont(ofSize: 11.5)
        warnLbl.numberOfLines = 0
        warnLbl.translatesAutoresizingMaskIntoConstraints = false

        let resetBtn = UIButton(type: .system)
        resetBtn.setTitle("Şifre Belirle", for: .normal)
        resetBtn.setTitleColor(.white, for: .normal)
        resetBtn.titleLabel?.font = UIFont.systemFont(ofSize: 11.5, weight: .bold)
        resetBtn.backgroundColor = UIColor(red: 1.0, green: 0x55 / 255.0, blue: 0.0, alpha: 1.0)
        resetBtn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        resetBtn.layer.cornerRadius = 6
        resetBtn.addTarget(self, action: #selector(resetTapped), for: .touchUpInside)
        resetBtn.translatesAutoresizingMaskIntoConstraints = false
        resetBtn.setContentHuggingPriority(.required, for: .horizontal)
        resetBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

        googleWarnBar.addSubview(warnLbl)
        googleWarnBar.addSubview(resetBtn)

        popupWebView.backgroundColor = UIColor(red: 0x10 / 255.0, green: 0x10 / 255.0, blue: 0x13 / 255.0, alpha: 1.0)
        popupWebView.isOpaque = false
        popupWebView.navigationDelegate = self
        popupWebView.uiDelegate = self
        popupWebView.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView(arrangedSubviews: [topBar, googleWarnBar, popupWebView])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            topBar.heightAnchor.constraint(equalToConstant: 46),
            titleLbl.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 14),
            titleLbl.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            closeBtn.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -14),
            closeBtn.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            titleLbl.trailingAnchor.constraint(lessThanOrEqualTo: closeBtn.leadingAnchor, constant: -10),

            warnLbl.topAnchor.constraint(equalTo: googleWarnBar.topAnchor, constant: 8),
            warnLbl.bottomAnchor.constraint(equalTo: googleWarnBar.bottomAnchor, constant: -8),
            warnLbl.leadingAnchor.constraint(equalTo: googleWarnBar.leadingAnchor, constant: 12),
            resetBtn.trailingAnchor.constraint(equalTo: googleWarnBar.trailingAnchor, constant: -12),
            resetBtn.centerYAnchor.constraint(equalTo: googleWarnBar.centerYAnchor),
            warnLbl.trailingAnchor.constraint(lessThanOrEqualTo: resetBtn.leadingAnchor, constant: -8)
        ])
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed && !notifiedDismiss {
            notifiedDismiss = true
            onDismiss()
        }
    }

    @objc private func closeTapped() {
        dismiss(animated: true) { [weak self] in
            guard let self, !self.notifiedDismiss else { return }
            self.notifiedDismiss = true
            self.onDismiss()
        }
    }

    @objc private func resetTapped() {
        onOpenResetUrl()
    }

    private func updateBanner(for url: URL?) {
        let host = url?.host?.lowercased() ?? ""
        let isGoogle = host.contains("google.com") || host.contains("googleusercontent.com")
        googleWarnBar.isHidden = !isGoogle
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        updateBanner(for: webView.url)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        updateBanner(for: webView.url)
    }

    func webViewDidClose(_ webView: WKWebView) {
        closeTapped()
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        updateBanner(for: navigationAction.request.url)
        decisionHandler(.allow)
    }
}

final class MainViewController: UIViewController, WKNavigationDelegate, WKUIDelegate {
    private static let desktopUA =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    private static let signinUrl = "https://soundcloud.com/signin"
    private static let uploadUrl = "https://soundcloud.com/upload"
    private static let monetizeUrl = "https://artists.soundcloud.com/monetization/soundcloud"
    private static let discoverUrl = "https://soundcloud.com/discover"

    private let bridge = NativeBridge.shared
    private let dataStore = WKWebsiteDataStore.default()
    private let ipcQueue = DispatchQueue(label: "com.scstudio.app.ipc", qos: .userInitiated)

    private var mainWebView: WKWebView!
    private var scWebView: WKWebView?
    private var scVisible = false
    private var scBounds: CGRect?

    private var loginOverlay: UIView?
    private var loginWebView: WKWebView?
    private var loginUrlLabel: UILabel?
    private var openedForLogin = false
    private var pendingAddPrevUserId: String?
    private weak var activePopup: PopupViewController?

    private var currentScUrl = ""
    private var currentLoginUrl = ""
    private var latestScRequestedUrl = ""

    private var uploadSeq = 0
    private var monetizeSeq = 0
    private var pendingUploadJob: ([String: Any], Int)?
    private var pendingMonetizeJob: ([String: Any], Int)?
    private var authWallWorkItem: DispatchWorkItem?
    private var loginCookieTimer: Timer?
    private var lastCheckedOauthCookie = ""
    private var lastSyncedScOauthCookie = ""

    private var lastValidatedToken = ""
    private var lastValidatedStatus = 0
    private var lastValidatedAtMs: TimeInterval = 0

    private var scNavTimestamps: [TimeInterval] = []
    private var scLoopCleanTokenTried = false
    private var scLoopRecovering = false
    private var scSettleWorkItem: DispatchWorkItem?

    private lazy var scBridgeJs: String = bridge.getScBridgeJs()

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0x0d / 255.0, green: 0x0d / 255.0, blue: 0x10 / 255.0, alpha: 1.0)

        let port = bridge.ensureStarted()

        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = dataStore
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.defaultWebpagePreferences.preferredContentMode = .mobile

        let ipcShim = WKUserScript(
            source: """
            window.ipc = {
              postMessage: function(m) {
                try {
                  window.webkit.messageHandlers.ipc.postMessage(typeof m === "string" ? m : JSON.stringify(m));
                } catch (e) {}
              }
            };
            """,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        cfg.userContentController.addUserScript(ipcShim)
        cfg.userContentController.add(
            WeakScriptMessageHandler(owner: self) { [weak self] msg in
                self?.handleMainIpc(msg.body)
            },
            name: "ipc"
        )

        mainWebView = WKWebView(frame: .zero, configuration: cfg)
        mainWebView.backgroundColor = UIColor(red: 0x0a / 255.0, green: 0x0a / 255.0, blue: 0x0c / 255.0, alpha: 1.0)
        mainWebView.isOpaque = false
        mainWebView.navigationDelegate = self
        mainWebView.scrollView.contentInsetAdjustmentBehavior = .never
        mainWebView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(mainWebView)

        NSLayoutConstraint.activate([
            mainWebView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            mainWebView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            mainWebView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            mainWebView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])

        bridge.attachController(self) { [weak self] json in
            self?.handleUiEvent(json)
        }

        if port > 0, let url = URL(string: "http://127.0.0.1:\(port)/") {
            ensureScSessionSynced {}
            mainWebView.load(URLRequest(url: url))
        } else {
            bridge.showToast("SC Studio sunucusu başlatılamadı.")
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        mainWebView.evaluateJavascriptShim("window.syncScWebviewBounds && window.syncScWebviewBounds()")
        if let wv = scWebView, let b = scBounds {
            wv.frame = CGRect(
                x: mainWebView.frame.minX + b.origin.x,
                y: mainWebView.frame.minY + b.origin.y,
                width: max(80, b.width),
                height: max(80, b.height)
            )
        }
    }

    deinit {
        bridge.detachController(self)
        loginCookieTimer?.invalidate()
        authWallWorkItem?.cancel()
        scSettleWorkItem?.cancel()
    }

    // --------------------------------------------------------- Main WebView IPC

    private func handleMainIpc(_ rawBody: Any) {
        guard let str = rawBody as? String,
              let data = str.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = obj["type"] as? String else {
            return
        }

        switch type {
        case "ui_ready":
            mainWebView.isHidden = false
        case "sc_view":
            let visible = (obj["visible"] as? Bool) ?? false
            let x = CGFloat((obj["x"] as? NSNumber)?.doubleValue ?? 0.0)
            let y = CGFloat((obj["y"] as? NSNumber)?.doubleValue ?? 48.0)
            let w = CGFloat((obj["w"] as? NSNumber)?.doubleValue ?? 320.0)
            let h = CGFloat((obj["h"] as? NSNumber)?.doubleValue ?? 400.0)
            applyScBounds(visible: visible, x: x, y: y, w: w, h: h)
        default:
            break
        }
    }

    private func handleScBridgeMessage(_ rawBody: Any, isLoginView: Bool) {
        guard let msg = rawBody as? String else { return }
        let page = isLoginView ? currentLoginUrl : currentScUrl
        ipcQueue.async { [weak self] in
            guard let self else { return }
            let resolved = page.isEmpty ? "https://soundcloud.com" : page
            self.bridge.handleScIpc(page: resolved, body: msg)
        }
    }

    // --------------------------------------------------------- SoundCloud WebView config

    private func buildSoundCloudWebView(isLoginView: Bool) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = dataStore
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        cfg.defaultWebpagePreferences.preferredContentMode = isLoginView ? .mobile : .desktop

        let ipcShim = WKUserScript(
            source: """
            window.ipc = {
              postMessage: function(m) {
                try {
                  window.webkit.messageHandlers.ipc.postMessage(typeof m === "string" ? m : JSON.stringify(m));
                } catch (e) {}
              }
            };
            """,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        cfg.userContentController.addUserScript(ipcShim)
        cfg.userContentController.add(
            WeakScriptMessageHandler(owner: self) { [weak self] msg in
                self?.handleScBridgeMessage(msg.body, isLoginView: isLoginView)
            },
            name: "ipc"
        )

        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.backgroundColor = UIColor(red: 0x10 / 255.0, green: 0x10 / 255.0, blue: 0x13 / 255.0, alpha: 1.0)
        wv.isOpaque = false
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        if !isLoginView {
            wv.customUserAgent = MainViewController.desktopUA
        }
        return wv
    }

    private func isSoundCloudHost(_ urlString: String) -> Bool {
        guard let host = URL(string: urlString)?.host?.lowercased() else { return false }
        return host == "soundcloud.com" || host == "m.soundcloud.com" || host == "artists.soundcloud.com"
    }

    private func injectBridgeIfSc(_ wv: WKWebView, urlString: String, isLoginView: Bool) {
        guard isSoundCloudHost(urlString) else { return }
        let viewportFix: String
        if !isLoginView {
            viewportFix = """
            if (!window.__scsViewportScaled) {
              window.__scsViewportScaled = true;
              var w = Math.max(window.innerWidth || document.documentElement.clientWidth || 360, 320);
              var targetW = 1100;
              var scale = Math.min(1.0, Math.max(0.25, w / targetW)).toFixed(3);
              var m = document.querySelector('meta[name="viewport"]');
              if (!m && document.head) { m = document.createElement('meta'); m.name = 'viewport'; document.head.appendChild(m); }
              if (m) m.setAttribute('content', 'width=' + targetW + ', initial-scale=' + scale + ', minimum-scale=0.25, maximum-scale=3.0, user-scalable=yes');
            }
            """
        } else {
            viewportFix = ""
        }
        let script = "if (!window.__scsBridgeLoaded) { window.__scsBridgeLoaded = true;\n\(scBridgeJs)\n}\n\(viewportFix)"
        wv.evaluateJavaScript(script, completionHandler: nil)
    }

    private func ensureScWebView(startUrl: String) -> WKWebView {
        if let existing = scWebView { return existing }
        let wv = buildSoundCloudWebView(isLoginView: false)
        wv.isHidden = !scVisible
        if let b = scBounds {
            wv.frame = CGRect(
                x: mainWebView.frame.minX + b.origin.x,
                y: mainWebView.frame.minY + b.origin.y,
                width: max(80, b.width),
                height: max(80, b.height)
            )
        } else {
            wv.frame = mainWebView.frame
        }
        if let overlay = loginOverlay {
            view.insertSubview(wv, belowSubview: overlay)
        } else {
            view.addSubview(wv)
        }
        scWebView = wv
        loadScUrlAfterSync(wv, urlString: startUrl)
        return wv
    }

    private func applyScBounds(visible: Bool, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) {
        scVisible = visible
        if w >= 80 && h >= 80 {
            scBounds = CGRect(x: x, y: y, width: w, height: h)
        }
        if visible && scWebView == nil {
            _ = ensureScWebView(startUrl: MainViewController.discoverUrl)
        }
        if let wv = scWebView {
            if let b = scBounds {
                wv.frame = CGRect(
                    x: mainWebView.frame.minX + b.origin.x,
                    y: mainWebView.frame.minY + b.origin.y,
                    width: max(80, b.width),
                    height: max(80, b.height)
                )
            }
            wv.isHidden = !visible
        }
        updateNativeBrowserState()
    }

    private func updateNativeBrowserState() {
        let open = scVisible || loginOverlay != nil
        let url: String
        if scVisible {
            url = currentScUrl
        } else if loginOverlay != nil {
            url = currentLoginUrl
        } else {
            url = ""
        }
        ipcQueue.async { [weak self] in
            self?.bridge.updateBrowserState(open: open, url: url)
        }
    }

    // --------------------------------------------------------- WKNavigationDelegate & WKUIDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        let s = url.absoluteString
        if webView === mainWebView {
            if s.hasPrefix("http://127.0.0.1") || s.hasPrefix("http://localhost") || s.hasPrefix("about:") {
                decisionHandler(.allow)
            } else if s.hasPrefix("https://") || s.hasPrefix("http://") {
                bridge.openExternalUrl(s)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.cancel)
            }
            return
        }

        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "https" || scheme == "http" || scheme == "about" {
            decisionHandler(.allow)
        } else {
            bridge.openExternalUrl(s)
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard webView !== mainWebView, let urlStr = webView.url?.absoluteString, !urlStr.isEmpty else {
            return
        }
        if webView === loginWebView {
            currentLoginUrl = urlStr
            loginUrlLabel?.text = urlStr
            updateNativeBrowserState()
        } else if webView === scWebView {
            currentScUrl = urlStr
            updateNativeBrowserState()
            checkMonetizeAuthWall(urlStr)

            if !scLoopRecovering {
                scSettleWorkItem?.cancel()
                scSettleWorkItem = nil
                let host = webView.url?.host?.lowercased() ?? ""
                if host == "soundcloud.com" || host.hasSuffix(".soundcloud.com") {
                    let now = Date().timeIntervalSince1970
                    while let first = scNavTimestamps.first, now - first > 8.0 {
                        scNavTimestamps.removeFirst()
                    }
                    scNavTimestamps.append(now)
                    if scNavTimestamps.count >= 5 {
                        recoverFromScLoop(webView)
                    }
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard webView !== mainWebView, let urlStr = webView.url?.absoluteString, !urlStr.isEmpty else {
            return
        }
        let isLogin = (webView === loginWebView)
        if isLogin {
            currentLoginUrl = urlStr
            loginUrlLabel?.text = urlStr
        } else {
            currentScUrl = urlStr
        }
        updateNativeBrowserState()
        injectBridgeIfSc(webView, urlString: urlStr, isLoginView: isLogin)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView !== mainWebView, let urlStr = webView.url?.absoluteString, !urlStr.isEmpty else {
            return
        }
        let isLogin = (webView === loginWebView)
        if isLogin {
            currentLoginUrl = urlStr
            loginUrlLabel?.text = urlStr
            updateNativeBrowserState()
            injectBridgeIfSc(webView, urlString: urlStr, isLoginView: true)
            if openedForLogin {
                checkLoginCookieFallback()
            }
        } else if webView === scWebView {
            currentScUrl = urlStr
            updateNativeBrowserState()
            injectBridgeIfSc(webView, urlString: urlStr, isLoginView: false)
            if !scLoopRecovering {
                syncAndSnapshotDirectScLogin()
                scSettleWorkItem?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self, !self.scLoopRecovering else { return }
                    self.scLoopCleanTokenTried = false
                    self.scNavTimestamps.removeAll()
                }
                scSettleWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 4.0, execute: work)
            }
            checkPendingJobs(webView, urlString: urlStr)
        }
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard webView !== mainWebView else {
            if let u = navigationAction.request.url?.absoluteString {
                bridge.openExternalUrl(u)
            }
            return nil
        }
        let isLogin = (webView === loginWebView)
        let ua = isLogin ? nil : MainViewController.desktopUA
        let popup = PopupViewController(
            configuration: configuration,
            userAgent: ua,
            onOpenResetUrl: { [weak self] in
                self?.bridge.openExternalUrl(MainViewController.signinUrl)
            },
            onDismiss: { [weak self] in
                guard let self, !isLogin else { return }
                self.findOauthCookieAcrossDomains { mainTok, anyTok in
                    guard let tok = anyTok, !tok.isEmpty else { return }
                    self.syncAndSnapshotDirectScLogin()
                    if mainTok == nil || mainTok?.isEmpty == true, let c = self.makeOauthCookie(token: tok) {
                        self.setCookiesAndFlush([c]) {
                            self.scWebView?.reload()
                        }
                    } else {
                        self.scWebView?.reload()
                    }
                }
            }
        )
        if let active = activePopup, active.presentingViewController != nil {
            active.dismiss(animated: false)
        }
        activePopup = popup
        popup.loadViewIfNeeded()
        present(popup, animated: true, completion: nil)
        return popup.webView
    }

    // --------------------------------------------------------- Upload & Monetize Automation

    private func checkPendingJobs(_ wv: WKWebView, urlString: String) {
        if let (job, seq) = pendingUploadJob {
            let tag = "scs=\(seq)"
            if urlString.hasPrefix(MainViewController.uploadUrl) && urlString.contains(tag) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                    guard let self, let cur = self.pendingUploadJob, cur.1 == seq, self.scWebView === wv else {
                        return
                    }
                    self.injectUploadJob(wv, job: cur.0)
                    self.pendingUploadJob = nil
                }
            }
        }

        if let (mjob, seq) = pendingMonetizeJob {
            let tag = "scs_m=\(seq)"
            if urlString.hasPrefix(MainViewController.monetizeUrl) && urlString.contains(tag) {
                cancelAuthWallCheck()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                    guard let self, let cur = self.pendingMonetizeJob, cur.1 == seq, self.scWebView === wv else {
                        return
                    }
                    self.injectMonetizeJob(wv, job: cur.0)
                    self.pendingMonetizeJob = nil
                }
            }
        }
    }

    private func checkMonetizeAuthWall(_ urlString: String) {
        guard pendingMonetizeJob != nil else {
            cancelAuthWallCheck()
            return
        }
        let onWall = urlString.contains("secure.soundcloud.com/web-auth") || urlString.contains("soundcloud.com/signin")
        if onWall {
            if authWallWorkItem == nil {
                let item = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    if self.pendingMonetizeJob != nil {
                        self.pendingMonetizeJob = nil
                        self.bridge.showToast("artists.soundcloud.com oturumu kapalı — SoundCloud sekmesinden giriş yapıp tekrar deneyin.")
                    }
                }
                authWallWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 6.0, execute: item)
            }
        } else {
            cancelAuthWallCheck()
        }
    }

    private func cancelAuthWallCheck() {
        authWallWorkItem?.cancel()
        authWallWorkItem = nil
    }

    private func jsonQuote(_ val: Any?) -> String {
        guard let val, !(val is NSNull) else { return "null" }
        if let data = try? JSONSerialization.data(withJSONObject: [val]),
           let str = String(data: data, encoding: .utf8),
           str.count >= 2 {
            return String(str.dropFirst().dropLast())
        }
        return "null"
    }

    private func injectUploadJob(_ wv: WKWebView, job: [String: Any]) {
        wv.evaluateJavaScript("window.__scsResetUpload && window.__scsResetUpload()", completionHandler: nil)
        let audioB64 = (job["audio_b64"] as? String) ?? ""
        let chunkSize = 512 * 1024
        var idx = audioB64.startIndex
        while idx < audioB64.endIndex {
            let end = audioB64.index(idx, offsetBy: chunkSize, limitedBy: audioB64.endIndex) ?? audioB64.endIndex
            let chunk = String(audioB64[idx..<end])
            wv.evaluateJavaScript("window.__scsAppendAudio && window.__scsAppendAudio(\"\(chunk)\")", completionHandler: nil)
            idx = end
        }
        let fnJs = jsonQuote(job["filename"] as? String ?? "track.mp3")
        let titleJs = jsonQuote(job["title"] as? String ?? "Track")
        let coverJs = jsonQuote(job["cover_b64"])
        let autoJs = ((job["auto_submit"] as? Bool) ?? true) ? "true" : "false"
        let sharingJs = jsonQuote(job["sharing"] as? String ?? "public")
        let skipMonJs = ((job["skip_monetize"] as? Bool) ?? false) ? "true" : "false"
        let commit = "window.__scsCommitUpload && window.__scsCommitUpload(\(fnJs), \(titleJs), \(coverJs), \(autoJs), \(sharingJs), \(skipMonJs))"
        wv.evaluateJavaScript(commit, completionHandler: nil)
    }

    private func injectMonetizeJob(_ wv: WKWebView, job: [String: Any]) {
        let targetJs = jsonQuote(job["target_title"])
        let rejJs = ((job["resubmit_rejected"] as? Bool) ?? true) ? "true" : "false"
        let newJs = ((job["submit_unsubmitted"] as? Bool) ?? true) ? "true" : "false"
        let artistJs = jsonQuote(job["artist_hint"] as? String ?? "")
        let noteJs = jsonQuote(job["intro_note"] as? String ?? "")
        let script = "window.__scsStartMonetize && window.__scsStartMonetize(\(targetJs), \(rejJs), \(newJs), \(artistJs), \(noteJs))"
        wv.evaluateJavaScript(script, completionHandler: nil)
    }

    // --------------------------------------------------------- Login Overlay

    private func openLoginOverlay(urlString: String, forLogin: Bool) {
        openedForLogin = forLogin
        lastCheckedOauthCookie = ""
        if loginOverlay != nil {
            if let u = URL(string: urlString) {
                loginWebView?.load(URLRequest(url: u))
            }
            loginUrlLabel?.text = urlString
            updateNativeBrowserState()
            if forLogin { startLoginCookiePoll() }
            return
        }

        let container = UIView()
        container.backgroundColor = UIColor(red: 0x0d / 255.0, green: 0x0d / 255.0, blue: 0x10 / 255.0, alpha: 1.0)
        container.translatesAutoresizingMaskIntoConstraints = false

        let header = UIView()
        header.backgroundColor = UIColor(red: 0x12 / 255.0, green: 0x12 / 255.0, blue: 0x16 / 255.0, alpha: 1.0)
        header.translatesAutoresizingMaskIntoConstraints = false

        let backBtn = UIButton(type: .system)
        backBtn.setTitle("←", for: .normal)
        backBtn.setTitleColor(.white, for: .normal)
        backBtn.titleLabel?.font = UIFont.systemFont(ofSize: 18, weight: .semibold)
        backBtn.addTarget(self, action: #selector(loginBackTapped), for: .touchUpInside)
        backBtn.translatesAutoresizingMaskIntoConstraints = false
        backBtn.setContentHuggingPriority(.required, for: .horizontal)

        let urlLbl = UILabel()
        urlLbl.text = urlString
        urlLbl.textColor = UIColor(red: 0xa0 / 255.0, green: 0xa2 / 255.0, blue: 0xab / 255.0, alpha: 1.0)
        urlLbl.font = UIFont.systemFont(ofSize: 12)
        urlLbl.lineBreakMode = .byTruncatingTail
        urlLbl.translatesAutoresizingMaskIntoConstraints = false
        loginUrlLabel = urlLbl

        let closeBtn = UIButton(type: .system)
        closeBtn.setTitle("✕", for: .normal)
        closeBtn.setTitleColor(.white, for: .normal)
        closeBtn.titleLabel?.font = UIFont.systemFont(ofSize: 17, weight: .medium)
        closeBtn.addTarget(self, action: #selector(loginCloseTapped), for: .touchUpInside)
        closeBtn.translatesAutoresizingMaskIntoConstraints = false
        closeBtn.setContentHuggingPriority(.required, for: .horizontal)

        header.addSubview(backBtn)
        header.addSubview(urlLbl)
        header.addSubview(closeBtn)

        let infoBar = UIView()
        infoBar.backgroundColor = UIColor(red: 0x1c / 255.0, green: 0x14 / 255.0, blue: 0x10 / 255.0, alpha: 1.0)
        infoBar.isHidden = !forLogin
        infoBar.translatesAutoresizingMaskIntoConstraints = false

        let infoLbl = UILabel()
        infoLbl.text = "E-posta ve şifre ile giriş yapın (Google ile giriş uygulama içi tarayıcıda engellenir)"
        infoLbl.textColor = UIColor(red: 1.0, green: 0xd0 / 255.0, blue: 0xb8 / 255.0, alpha: 1.0)
        infoLbl.font = UIFont.systemFont(ofSize: 11.5)
        infoLbl.numberOfLines = 0
        infoLbl.translatesAutoresizingMaskIntoConstraints = false

        let resetBtn = UIButton(type: .system)
        resetBtn.setTitle("Şifre Belirle", for: .normal)
        resetBtn.setTitleColor(.white, for: .normal)
        resetBtn.titleLabel?.font = UIFont.systemFont(ofSize: 11.5, weight: .bold)
        resetBtn.backgroundColor = UIColor(red: 1.0, green: 0x55 / 255.0, blue: 0.0, alpha: 1.0)
        resetBtn.contentEdgeInsets = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        resetBtn.layer.cornerRadius = 6
        resetBtn.addTarget(self, action: #selector(loginResetTapped), for: .touchUpInside)
        resetBtn.translatesAutoresizingMaskIntoConstraints = false
        resetBtn.setContentHuggingPriority(.required, for: .horizontal)
        resetBtn.setContentCompressionResistancePriority(.required, for: .horizontal)

        infoBar.addSubview(infoLbl)
        infoBar.addSubview(resetBtn)

        let wv = buildSoundCloudWebView(isLoginView: true)
        wv.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView(arrangedSubviews: [header, infoBar, wv])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)

        view.addSubview(container)
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            container.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),

            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            header.heightAnchor.constraint(equalToConstant: 46),
            backBtn.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 12),
            backBtn.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            urlLbl.leadingAnchor.constraint(equalTo: backBtn.trailingAnchor, constant: 8),
            urlLbl.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            closeBtn.leadingAnchor.constraint(equalTo: urlLbl.trailingAnchor, constant: 8),
            closeBtn.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -12),
            closeBtn.centerYAnchor.constraint(equalTo: header.centerYAnchor),

            infoLbl.topAnchor.constraint(equalTo: infoBar.topAnchor, constant: 8),
            infoLbl.bottomAnchor.constraint(equalTo: infoBar.bottomAnchor, constant: -8),
            infoLbl.leadingAnchor.constraint(equalTo: infoBar.leadingAnchor, constant: 12),
            resetBtn.trailingAnchor.constraint(equalTo: infoBar.trailingAnchor, constant: -12),
            resetBtn.centerYAnchor.constraint(equalTo: infoBar.centerYAnchor),
            infoLbl.trailingAnchor.constraint(lessThanOrEqualTo: resetBtn.leadingAnchor, constant: -8)
        ])

        loginOverlay = container
        loginWebView = wv
        currentLoginUrl = urlString
        if let u = URL(string: urlString) {
            wv.load(URLRequest(url: u))
        }
        updateNativeBrowserState()
        if forLogin { startLoginCookiePoll() }
    }

    @objc private func loginBackTapped() {
        if loginWebView?.canGoBack == true {
            loginWebView?.goBack()
        } else {
            closeLoginOverlay(manual: true)
        }
    }

    @objc private func loginCloseTapped() {
        closeLoginOverlay(manual: true)
    }

    @objc private func loginResetTapped() {
        bridge.openExternalUrl(MainViewController.signinUrl)
    }

    private func startLoginCookiePoll() {
        stopLoginCookiePoll()
        loginCookieTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            guard let self, self.loginOverlay != nil, self.openedForLogin else { return }
            self.checkLoginCookieFallback()
        }
    }

    private func stopLoginCookiePoll() {
        loginCookieTimer?.invalidate()
        loginCookieTimer = nil
    }

    private func checkLoginCookieFallback() {
        findOauthCookieAcrossDomains { [weak self] _, anyTok in
            guard let self, let tok = anyTok, tok.count >= 12 else { return }
            if tok == self.lastCheckedOauthCookie { return }
            self.lastCheckedOauthCookie = tok
            self.ipcQueue.async { [weak self] in
                self?.bridge.checkOauthCookie(token: tok)
            }
        }
    }

    private func closeLoginOverlay(manual: Bool) {
        guard let overlay = loginOverlay else { return }
        stopLoginCookiePoll()
        loginWebView?.stopLoading()
        loginWebView?.removeFromSuperview()
        loginWebView = nil
        loginUrlLabel = nil
        overlay.removeFromSuperview()
        loginOverlay = nil
        currentLoginUrl = ""
        openedForLogin = false

        if manual {
            ipcQueue.async { [weak self] in
                self?.bridge.cancelPendingLogin()
            }
            let prevId = pendingAddPrevUserId
            pendingAddPrevUserId = nil
            if let prevId, !prevId.isEmpty {
                restoreAccountSession(userId: prevId) { [weak self] ok in
                    if !ok {
                        self?.ipcQueue.async {
                            self?.bridge.clearAuth()
                        }
                    }
                }
            }
        }
        updateNativeBrowserState()
    }

    // --------------------------------------------------------- Cookie Management & Validation

    private func clearScCookies(onDone: @escaping () -> Void) {
        lastCheckedOauthCookie = ""
        lastSyncedScOauthCookie = ""
        lastValidatedToken = ""
        lastValidatedStatus = 0
        lastValidatedAtMs = 0

        let cookieStore = dataStore.httpCookieStore
        let nonCookieTypes: Set<String> = [
            WKWebsiteDataTypeDiskCache,
            WKWebsiteDataTypeMemoryCache,
            WKWebsiteDataTypeLocalStorage,
            WKWebsiteDataTypeSessionStorage,
            WKWebsiteDataTypeIndexedDBDatabases
        ]
        dataStore.removeData(ofTypes: nonCookieTypes, modifiedSince: .distantPast) { [weak self] in
            guard let self else { return }
            cookieStore.getAllCookies { cookies in
                let scCookies = cookies.filter { self.isSoundCloudCookieDomain($0.domain) }
                if scCookies.isEmpty {
                    DispatchQueue.main.async { onDone() }
                    return
                }
                let grp = DispatchGroup()
                for c in scCookies {
                    grp.enter()
                    cookieStore.delete(c) {
                        grp.leave()
                    }
                }
                grp.notify(queue: .main) {
                    onDone()
                }
            }
        }
    }

    private func isSoundCloudCookieDomain(_ domain: String) -> Bool {
        let d = domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        return d == "soundcloud.com" || d.hasSuffix(".soundcloud.com")
    }

    private func validateTokenCached(_ token: String, force: Bool = false) -> Int {
        if token.count < 12 { return -1 }
        let now = Date().timeIntervalSince1970
        if !force && token == lastValidatedToken && (now - lastValidatedAtMs) < 60.0 && lastValidatedStatus != 0 {
            return lastValidatedStatus
        }
        let status = bridge.validateOauthToken(token: token)
        lastValidatedToken = token
        lastValidatedStatus = status
        lastValidatedAtMs = now
        return status
    }

    private func resetScLoopGuard() {
        scNavTimestamps.removeAll()
        scLoopCleanTokenTried = false
        scLoopRecovering = false
        scSettleWorkItem?.cancel()
        scSettleWorkItem = nil
    }

    private func recoverFromScLoop(_ wv: WKWebView) {
        scLoopRecovering = true
        scNavTimestamps.removeAll()
        scSettleWorkItem?.cancel()
        scSettleWorkItem = nil
        wv.stopLoading()

        findOauthCookieAcrossDomains { [weak self] _, anyTok in
            guard let self else { return }
            let alreadyTriedClean = self.scLoopCleanTokenTried
            self.ipcQueue.async { [weak self] in
                guard let self else { return }
                self.lastValidatedToken = ""
                self.lastValidatedStatus = 0
                self.lastValidatedAtMs = 0
                let validTok: String?
                if !alreadyTriedClean,
                   let tok = anyTok,
                   !tok.isEmpty,
                   self.validateTokenCached(tok, force: true) == 1 {
                    validTok = tok
                } else {
                    validTok = nil
                }

                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.scLoopCleanTokenTried = true
                    self.clearScCookies { [weak self] in
                        guard let self else { return }
                        if let validTok, let cookie = self.makeOauthCookie(token: validTok) {
                            self.setCookiesAndFlush([cookie]) { [weak self] in
                                guard let self else { return }
                                self.scLoopRecovering = false
                                self.latestScRequestedUrl = MainViewController.discoverUrl
                                if self.scWebView === wv, let u = URL(string: MainViewController.discoverUrl) {
                                    wv.load(URLRequest(url: u))
                                }
                            }
                        } else {
                            self.scLoopRecovering = false
                            self.bridge.showToast("SoundCloud oturumunun süresi dolmuş — lütfen yeniden giriş yapın.")
                            self.latestScRequestedUrl = MainViewController.discoverUrl
                            if self.scWebView === wv, let u = URL(string: MainViewController.discoverUrl) {
                                wv.load(URLRequest(url: u))
                            }
                        }
                    }
                }
            }
        }
    }

    private func makeOauthCookie(token: String) -> HTTPCookie? {
        HTTPCookie(properties: [
            .name: "oauth_token",
            .value: token,
            .domain: ".soundcloud.com",
            .path: "/",
            .secure: "TRUE",
            .expires: Date().addingTimeInterval(30 * 24 * 3600)
        ])
    }

    private func setCookiesAndFlush(_ cookies: [HTTPCookie], onDone: @escaping () -> Void) {
        if cookies.isEmpty {
            DispatchQueue.main.async { onDone() }
            return
        }
        let store = dataStore.httpCookieStore
        let grp = DispatchGroup()
        for c in cookies {
            grp.enter()
            store.setCookie(c) {
                grp.leave()
            }
        }
        grp.notify(queue: .main) {
            onDone()
        }
    }

    private func findOauthCookieAcrossDomains(completion: @escaping (String?, String?) -> Void) {
        dataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            guard let self else {
                DispatchQueue.main.async { completion(nil, nil) }
                return
            }
            var mainTok: String?
            var anyTok: String?
            for c in cookies where c.name == "oauth_token" && c.value.count >= 12 {
                let d = c.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                if d == "soundcloud.com" {
                    mainTok = c.value
                    anyTok = c.value
                    break
                } else if self.isSoundCloudCookieDomain(d), anyTok == nil {
                    anyTok = c.value
                }
            }
            DispatchQueue.main.async {
                completion(mainTok, anyTok)
            }
        }
    }

    private func ensureScSessionSynced(onReady: @escaping () -> Void) {
        findOauthCookieAcrossDomains { [weak self] mainTok, anyTok in
            guard let self else {
                onReady()
                return
            }
            self.ipcQueue.async { [weak self] in
                guard let self else { return }
                if let mainTok, !mainTok.isEmpty {
                    let status = self.validateTokenCached(mainTok)
                    if status != -1 {
                        DispatchQueue.main.async { onReady() }
                        return
                    }
                    let sessionRaw = self.bridge.loadCurrentAccountSession()
                    var freshTok: String?
                    if let rawData = sessionRaw.data(using: .utf8),
                       let data = (try? JSONSerialization.jsonObject(with: rawData)) as? [String: Any],
                       (data["signed_in"] as? Bool) == true {
                        for key in ["token", "access_token"] {
                            let cand = (data[key] as? String) ?? ""
                            if cand.count >= 12 && cand != mainTok && self.validateTokenCached(cand) == 1 {
                                freshTok = cand
                                break
                            }
                        }
                    }
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.clearScCookies { [weak self] in
                            guard let self else { return }
                            if let freshTok, let cookie = self.makeOauthCookie(token: freshTok) {
                                self.setCookiesAndFlush([cookie], onDone: onReady)
                            } else {
                                onReady()
                            }
                        }
                    }
                    return
                }

                var candidates: [String] = []
                var seen = Set<String>()
                func addCand(_ s: String?) {
                    guard let s, s.count >= 12, seen.insert(s).inserted else { return }
                    candidates.append(s)
                }
                addCand(anyTok)

                let sessionRaw = self.bridge.loadCurrentAccountSession()
                if let rawData = sessionRaw.data(using: .utf8),
                   let data = (try? JSONSerialization.jsonObject(with: rawData)) as? [String: Any],
                   (data["signed_in"] as? Bool) == true {
                    addCand(data["token"] as? String)
                    addCand(data["access_token"] as? String)
                    if let cookies = data["cookies"] as? [[String: Any]] {
                        for c in cookies where (c["name"] as? String) == "oauth_token" {
                            addCand(c["value"] as? String)
                        }
                    }
                }

                var validTok: String?
                var anyTokExpired = false
                for cand in candidates {
                    let st = self.validateTokenCached(cand)
                    if st == 1 {
                        validTok = cand
                        break
                    }
                    if cand == anyTok && st == -1 {
                        anyTokExpired = true
                    }
                }

                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if let validTok, let cookie = self.makeOauthCookie(token: validTok) {
                        if let anyTok, !anyTok.isEmpty, anyTok != validTok {
                            self.clearScCookies { [weak self] in
                                self?.setCookiesAndFlush([cookie], onDone: onReady)
                            }
                        } else {
                            self.setCookiesAndFlush([cookie], onDone: onReady)
                        }
                    } else if anyTokExpired {
                        self.clearScCookies { onReady() }
                    } else {
                        onReady()
                    }
                }
            }
        }
    }

    private func loadScUrlAfterSync(_ wv: WKWebView, urlString: String) {
        latestScRequestedUrl = urlString
        ensureScSessionSynced { [weak self, weak wv] in
            guard let self, let wv, self.scWebView === wv, self.latestScRequestedUrl == urlString else {
                return
            }
            if let u = URL(string: urlString) {
                wv.load(URLRequest(url: u))
            }
        }
    }

    private func syncAndSnapshotDirectScLogin() {
        findOauthCookieAcrossDomains { [weak self] mainTok, anyTok in
            guard let self, let anyTok, !anyTok.isEmpty, anyTok != self.lastSyncedScOauthCookie else {
                return
            }
            self.ipcQueue.async { [weak self] in
                guard let self else { return }
                let status = self.validateTokenCached(anyTok)
                guard status == 1 else { return }
                self.lastSyncedScOauthCookie = anyTok

                let raw = self.bridge.getCurrentIdentity()
                let cur = (raw.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
                let uid = (cur["user_id"] as? String) ?? ""
                let uname = (cur["username"] as? String) ?? ""

                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    if mainTok != anyTok, let c = self.makeOauthCookie(token: anyTok) {
                        self.setCookiesAndFlush([c]) { [weak self] in
                            if !uid.isEmpty && !uname.isEmpty {
                                self?.snapshotIdentityCookies(cur)
                            }
                        }
                    } else if !uid.isEmpty && !uname.isEmpty {
                        self.snapshotIdentityCookies(cur)
                    }
                }
            }
        }
    }

    private func snapshotScCookiesJson(completion: @escaping (String) -> Void) {
        dataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            guard let self else {
                DispatchQueue.main.async { completion("[]") }
                return
            }
            var seen = Set<String>()
            var arr: [[String: Any]] = []
            for c in cookies where self.isSoundCloudCookieDomain(c.domain) {
                let rawDom = c.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                let forceDomainSc = c.name == "oauth_token"
                let isDomainCookie = forceDomainSc || c.domain.hasPrefix(".")
                let storedDomain = forceDomainSc ? "soundcloud.com" : rawDom
                let hostOnly = !isDomainCookie && storedDomain != "soundcloud.com"
                let key = "\(storedDomain)|\(c.name)"
                if !seen.insert(key).inserted { continue }
                let exp: Any = c.expiresDate.map { Int64($0.timeIntervalSince1970) } ?? NSNull()
                arr.append([
                    "name": c.name,
                    "value": c.value,
                    "domain": storedDomain,
                    "path": c.path.isEmpty ? "/" : c.path,
                    "secure": c.isSecure,
                    "http_only": false,
                    "same_site": 0,
                    "expires": exp,
                    "host_only": hostOnly
                ])
            }
            let jsonStr = (try? JSONSerialization.data(withJSONObject: arr)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
            DispatchQueue.main.async { completion(jsonStr) }
        }
    }

    private func snapshotIdentityCookies(_ identity: [String: Any]) {
        let uid = (identity["user_id"] as? String) ?? ""
        let uname = (identity["username"] as? String) ?? ""
        guard !uid.isEmpty, !uname.isEmpty else { return }
        let avatar = (identity["avatar_url"] as? String) ?? ""
        let permalink = (identity["permalink_url"] as? String) ?? ""
        snapshotScCookiesJson { [weak self] cookiesJson in
            self?.ipcQueue.async {
                self?.bridge.saveAccountCookies(
                    userId: uid,
                    username: uname,
                    avatarUrl: avatar,
                    permalinkUrl: permalink,
                    cookiesJson: cookiesJson
                )
            }
        }
    }

    private func restoreAccountSession(userId: String, onComplete: @escaping (Bool) -> Void) {
        ipcQueue.async { [weak self] in
            guard let self else { return }
            let raw = self.bridge.loadAccountSession(userId: userId)
            guard let rawData = raw.data(using: .utf8),
                  let data = (try? JSONSerialization.jsonObject(with: rawData)) as? [String: Any],
                  (data["found"] as? Bool) == true else {
                DispatchQueue.main.async { onComplete(false) }
                return
            }

            let cookies = (data["cookies"] as? [[String: Any]]) ?? []
            let token = (data["token"] as? String) ?? ""
            if cookies.isEmpty && token.isEmpty {
                DispatchQueue.main.async { onComplete(false) }
                return
            }

            var cookieOauthTok = ""
            for c in cookies where (c["name"] as? String) == "oauth_token" {
                let v = (c["value"] as? String) ?? ""
                if v.count >= 12 {
                    cookieOauthTok = v
                    break
                }
            }
            let bestTok = [cookieOauthTok, token].first { $0.count >= 12 }
            let verifiedTok: String? = if let bestTok, self.validateTokenCached(bestTok) != -1 {
                bestTok
            } else {
                nil
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.clearScCookies { [weak self] in
                    guard let self else { return }
                    var built: [HTTPCookie] = []
                    for c in cookies {
                        let name = (c["name"] as? String) ?? ""
                        let value = (c["value"] as? String) ?? ""
                        var dom = ((c["domain"] as? String) ?? "soundcloud.com")
                            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                        let path = (c["path"] as? String) ?? "/"
                        let secure = (c["secure"] as? Bool) ?? true
                        var hostOnly = (c["host_only"] as? Bool) ?? false
                        if name.isEmpty || dom.isEmpty { continue }
                        if name == "oauth_token" {
                            if verifiedTok == nil { continue }
                            dom = "soundcloud.com"
                            hostOnly = false
                        }
                        var props: [HTTPCookiePropertyKey: Any] = [
                            .name: name,
                            .value: value,
                            .domain: hostOnly ? dom : ".\(dom)",
                            .path: path
                        ]
                        if secure {
                            props[.secure] = "TRUE"
                        }
                        if let exp = (c["expires"] as? NSNumber)?.doubleValue, exp > 0 {
                            props[.expires] = Date(timeIntervalSince1970: exp)
                        }
                        if let cookie = HTTPCookie(properties: props) {
                            built.append(cookie)
                        }
                    }
                    if let verifiedTok, let oauthCookie = self.makeOauthCookie(token: verifiedTok) {
                        built.append(oauthCookie)
                    }
                    self.setCookiesAndFlush(built) { [weak self] in
                        guard let self else { return }
                        self.ipcQueue.async {
                            let applied = self.bridge.applyAccountAuth(userId: userId)
                            DispatchQueue.main.async {
                                if let wv = self.scWebView {
                                    self.loadScUrlAfterSync(wv, urlString: MainViewController.discoverUrl)
                                }
                                onComplete(applied)
                            }
                        }
                    }
                }
            }
        }
    }

    // --------------------------------------------------------- UiEvent Dispatcher

    private func handleUiEvent(_ jsonStr: String) {
        guard let data = jsonStr.data(using: .utf8),
              let ev = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = ev["type"] as? String else {
            return
        }

        switch type {
        case "OpenBrowser":
            let url = (ev["url"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? MainViewController.discoverUrl
            let forLogin = (url == MainViewController.signinUrl)
            openLoginOverlay(urlString: url, forLogin: forLogin)

        case "ScBounds":
            let visible = (ev["visible"] as? Bool) ?? false
            let x = CGFloat((ev["x"] as? NSNumber)?.doubleValue ?? 0.0)
            let y = CGFloat((ev["y"] as? NSNumber)?.doubleValue ?? 48.0)
            let w = CGFloat((ev["w"] as? NSNumber)?.doubleValue ?? 320.0)
            let h = CGFloat((ev["h"] as? NSNumber)?.doubleValue ?? 400.0)
            applyScBounds(visible: visible, x: x, y: y, w: w, h: h)

        case "ScNavigate":
            let cmd = (ev["target"] as? String) ?? ""
            resetScLoopGuard()
            if let existing = scWebView {
                switch cmd {
                case "back":
                    if existing.canGoBack { existing.goBack() }
                case "forward":
                    if existing.canGoForward { existing.goForward() }
                case "reload":
                    existing.reload()
                default:
                    if cmd.hasPrefix("https://") {
                        loadScUrlAfterSync(existing, urlString: cmd)
                    }
                }
            } else {
                _ = ensureScWebView(startUrl: cmd.hasPrefix("https://") ? cmd : MainViewController.discoverUrl)
            }

        case "ScClearSession":
            pendingAddPrevUserId = nil
            pendingUploadJob = nil
            pendingMonetizeJob = nil
            latestScRequestedUrl = ""
            resetScLoopGuard()
            cancelAuthWallCheck()
            if loginOverlay != nil { closeLoginOverlay(manual: false) }
            scWebView?.stopLoading()
            scWebView?.removeFromSuperview()
            scWebView = nil
            scVisible = false
            clearScCookies {}
            updateNativeBrowserState()

        case "ScSetOauthCookie":
            let tok = (ev["token"] as? String) ?? ""
            pendingAddPrevUserId = nil
            resetScLoopGuard()
            if loginOverlay != nil { closeLoginOverlay(manual: false) }
            clearScCookies { [weak self] in
                guard let self else { return }
                let entries = self.makeOauthCookie(token: tok).map { [$0] } ?? []
                self.setCookiesAndFlush(entries) {
                    if let wv = self.scWebView {
                        self.loadScUrlAfterSync(wv, urlString: MainViewController.discoverUrl)
                    }
                }
            }

        case "SnapshotAccount":
            if let id = ev["identity"] as? [String: Any] {
                snapshotIdentityCookies(id)
            }

        case "AddAccount":
            ipcQueue.async { [weak self] in
                guard let self else { return }
                let raw = self.bridge.getCurrentIdentity()
                let cur = (raw.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
                DispatchQueue.main.async {
                    let uid = (cur["user_id"] as? String) ?? ""
                    let uname = (cur["username"] as? String) ?? ""
                    if !uid.isEmpty && !uname.isEmpty {
                        self.snapshotIdentityCookies(cur)
                        if self.pendingAddPrevUserId == nil {
                            self.pendingAddPrevUserId = uid
                        }
                    }
                    self.pendingUploadJob = nil
                    self.pendingMonetizeJob = nil
                    self.latestScRequestedUrl = ""
                    self.resetScLoopGuard()
                    self.cancelAuthWallCheck()
                    self.scWebView?.stopLoading()
                    self.scWebView?.removeFromSuperview()
                    self.scWebView = nil
                    self.scVisible = false
                    self.clearScCookies {
                        self.openLoginOverlay(urlString: MainViewController.signinUrl, forLogin: true)
                    }
                }
            }

        case "SwitchAccount":
            let from = ev["from"] as? [String: Any]
            let to = (ev["to"] as? String) ?? ""
            if let from, ((from["user_id"] as? String) ?? "") != to {
                snapshotIdentityCookies(from)
            }
            pendingAddPrevUserId = nil
            pendingUploadJob = nil
            pendingMonetizeJob = nil
            resetScLoopGuard()
            cancelAuthWallCheck()
            if loginOverlay != nil { closeLoginOverlay(manual: false) }
            restoreAccountSession(userId: to) { [weak self] ok in
                if !ok {
                    self?.clearScCookies {
                        self?.ipcQueue.async {
                            self?.bridge.clearAuth()
                        }
                    }
                }
            }

        case "ScInjectUpload":
            guard let job = ev["job"] as? [String: Any] else { return }
            cancelAuthWallCheck()
            resetScLoopGuard()
            pendingMonetizeJob = nil
            uploadSeq += 1
            let freshUrl = "\(MainViewController.uploadUrl)?scs=\(uploadSeq)"
            pendingUploadJob = (job, uploadSeq)
            if let wv = scWebView {
                loadScUrlAfterSync(wv, urlString: freshUrl)
            } else {
                _ = ensureScWebView(startUrl: freshUrl)
            }

        case "ScStartMonetize":
            guard let job = ev["job"] as? [String: Any] else { return }
            resetScLoopGuard()
            pendingUploadJob = nil
            monetizeSeq += 1
            let freshUrl = "\(MainViewController.monetizeUrl)?scs_m=\(monetizeSeq)"
            pendingMonetizeJob = (job, monetizeSeq)
            if let wv = scWebView {
                loadScUrlAfterSync(wv, urlString: freshUrl)
            } else {
                _ = ensureScWebView(startUrl: freshUrl)
            }

        case "ScCancelUpload":
            pendingUploadJob = nil
            pendingMonetizeJob = nil
            cancelAuthWallCheck()
            if let wv = scWebView {
                wv.evaluateJavaScript(
                    "window.__scsResetUpload && window.__scsResetUpload(); if (window.__scsMonetizeTimer) { clearInterval(window.__scsMonetizeTimer); window.__scsMonetizeTimer = null; }",
                    completionHandler: nil
                )
                if currentScUrl.hasPrefix(MainViewController.uploadUrl),
                   let u = URL(string: MainViewController.discoverUrl) {
                    wv.load(URLRequest(url: u))
                }
            }

        case "LoginDetected":
            pendingAddPrevUserId = nil
            ipcQueue.async { [weak self] in
                guard let self else { return }
                let raw = self.bridge.getCurrentIdentity()
                let cur = (raw.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    guard let self else { return }
                    self.findOauthCookieAcrossDomains { mainTok, anyTok in
                        let entries: [HTTPCookie]
                        if (mainTok == nil || mainTok?.isEmpty == true),
                           let anyTok, !anyTok.isEmpty,
                           let c = self.makeOauthCookie(token: anyTok) {
                            entries = [c]
                        } else {
                            entries = []
                        }
                        self.setCookiesAndFlush(entries) { [weak self] in
                            guard let self else { return }
                            self.snapshotIdentityCookies(cur)
                            self.resetScLoopGuard()
                            if self.openedForLogin {
                                self.closeLoginOverlay(manual: false)
                            }
                            if let wv = self.scWebView {
                                if self.currentScUrl.isEmpty || self.currentScUrl.contains("signin") {
                                    self.loadScUrlAfterSync(wv, urlString: MainViewController.discoverUrl)
                                } else {
                                    wv.reload()
                                }
                            }
                            self.bridge.showToast("SoundCloud hesabına giriş yapıldı")
                        }
                    }
                }
            }

        case "FocusMain":
            if loginOverlay != nil {
                closeLoginOverlay(manual: false)
            }

        default:
            break
        }
    }
}

private extension WKWebView {
    func evaluateJavascriptShim(_ js: String) {
        evaluateJavaScript(js, completionHandler: nil)
    }
}

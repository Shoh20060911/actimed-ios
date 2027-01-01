import UIKit
import Capacitor
import CoreMotion
import AuthenticationServices

/// The app's web view plus the phone features the page cannot reach by itself.
class ActimedViewController: CAPBridgeViewController {
    var darkMode = false { didSet { setNeedsStatusBarAppearanceUpdate() } }
    override var preferredStatusBarStyle: UIStatusBarStyle { darkMode ? .lightContent : .darkContent }

    override func capacitorDidLoad() {
        bridge?.registerPluginInstance(ActimedPhonePlugin())
    }

    /// uz.actimed.app://auth?code=... Waits until the page is ready when the app was closed.
    func deliver(_ url: URL, tries: Int = 40) {
        guard url.scheme == "uz.actimed.app", tries > 0,
              let data = try? JSONSerialization.data(withJSONObject: [url.absoluteString]),
              let arg = String(data: data, encoding: .utf8) else { return }
        let js = "(function(a){if(!window.actimedOpenUrl)return false;window.actimedOpenUrl(a[0]);return true})(\(arg))"
        let again = { [weak self] in DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self?.deliver(url, tries: tries - 1) } }
        guard let web = webView else { again(); return }
        web.evaluateJavaScript(js) { done, _ in if (done as? Bool) != true { again() } }
    }
}

@objc(ActimedPhonePlugin)
class ActimedPhonePlugin: CAPPlugin, CAPBridgedPlugin, ASWebAuthenticationPresentationContextProviding {
    let identifier = "ActimedPhonePlugin"
    let jsName = "ActimedPhone"
    let pluginMethods: [CAPPluginMethod] = [
        CAPPluginMethod(name: "steps", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "auth", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "print", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "share", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "shareFile", returnType: CAPPluginReturnPromise),
        CAPPluginMethod(name: "theme", returnType: CAPPluginReturnPromise)
    ]
    private let pedometer = CMPedometer()
    private var session: ASWebAuthenticationSession?

    /// Steps per day for the last 7 days. iPhone counts them also while the app is closed.
    @objc func steps(_ call: CAPPluginCall) {
        guard CMPedometer.isStepCountingAvailable() else { call.reject("unavailable"); return }
        let since = Date(timeIntervalSince1970: (call.getDouble("since") ?? 0) / 1000)
        let cal = Calendar.current, now = Date(), today = cal.startOfDay(for: now)
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.dateFormat = "yyyy-MM-dd"
        var hist: [String: Int] = [:]
        var failed = false
        let lock = NSLock(), group = DispatchGroup()
        for back in 0..<7 {
            guard let day = cal.date(byAdding: .day, value: -back, to: today),
                  let next = cal.date(byAdding: .day, value: 1, to: day) else { continue }
            let from = max(day, since), to = min(next, now)
            if from >= to { continue }
            let key = fmt.string(from: day)
            group.enter()
            pedometer.queryPedometerData(from: from, to: to) { data, error in
                lock.lock()
                if let n = data?.numberOfSteps.intValue { hist[key] = n } else if error != nil { failed = true }
                lock.unlock()
                group.leave()
            }
        }
        group.notify(queue: .main) {
            if hist.isEmpty && failed { call.reject("denied") } else { call.resolve(["hist": hist]) }
        }
    }

    /// Google sign-in in the system sign-in sheet.
    @objc func auth(_ call: CAPPluginCall) {
        guard let s = call.getString("url"), let url = URL(string: s), url.scheme == "https" else { call.reject("bad url"); return }
        DispatchQueue.main.async {
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "uz.actimed.app") { back, error in
                if let back = back { call.resolve(["url": back.absoluteString]) } else { call.reject(error?.localizedDescription ?? "cancelled") }
            }
            session.presentationContextProvider = self
            self.session = session
            if !session.start() { call.reject("cannot start") }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        return bridge?.viewController?.view.window ?? ASPresentationAnchor()
    }

    @objc func print(_ call: CAPPluginCall) {
        DispatchQueue.main.async {
            guard let web = self.bridge?.webView else { call.reject("no view"); return }
            let info = UIPrintInfo(dictionary: nil)
            info.jobName = call.getString("title") ?? "Actimed"
            info.outputType = .general
            let c = UIPrintInteractionController.shared
            c.printInfo = info
            c.printFormatter = web.viewPrintFormatter()
            c.present(animated: true) { _, _, _ in call.resolve() }
        }
    }

    @objc func share(_ call: CAPPluginCall) { present([call.getString("text") ?? ""], call) }

    @objc func shareFile(_ call: CAPPluginCall) {
        let name = (call.getString("name") ?? "actimed-data.json").replacingOccurrences(of: "/", with: "_")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do { try (call.getString("text") ?? "").write(to: file, atomically: true, encoding: .utf8) } catch { call.reject("write"); return }
        present([file], call)
    }

    private func present(_ items: [Any], _ call: CAPPluginCall) {
        DispatchQueue.main.async {
            guard let vc = self.bridge?.viewController else { call.reject("no view"); return }
            let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = vc.view
            vc.present(sheet, animated: true) { call.resolve() }
        }
    }

    @objc func theme(_ call: CAPPluginCall) {
        let dark = call.getBool("dark") ?? false
        DispatchQueue.main.async { (self.bridge?.viewController as? ActimedViewController)?.darkMode = dark; call.resolve() }
    }
}

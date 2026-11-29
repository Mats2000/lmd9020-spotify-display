// The way out to the phone page on the web (showcontrol.matiascevallos.com, see site/). Kept cheap
// on Vercel and Redis: with no phone looking the Mac only checks for taps every 10 s (one quick
// call, one Redis command); a phone looking wakes it, and then it holds a call open up to 2 s for
// taps (they arrive at once) and sends its state when it changed. Settings > "On the web" off
// sends nothing at all (phones are told once). Nothing is opened on the home network. The relay's
// address and secret are in the app's defaults (relayURL, relaySecret); without them this stays off.

import Foundation

final class Relay {
    private let show: Show
    private let url: URL
    private let secret: String
    private let session: URLSession
    private var lookingUntil = Date.distantPast
    private var sentAuth: [String: AnyHashable]?  // none set: the relay forgets any it had
    private var sentState: Data?, sentStateAt = Date.distantPast
    static let idleEvery = 10.0, lookingWait = 2.0

    init?(show: Show) {
        let d = UserDefaults.standard
        guard let u = d.string(forKey: "relayURL").flatMap(URL.init(string:)), let s = d.string(forKey: "relaySecret"), s.count >= 32 else { return nil }
        self.show = show
        url = u.appendingPathComponent("api/mac")
        secret = s
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 45
        session = URLSession(configuration: c)
        Thread { self.loop() }.start()
    }

    private func loop() {
        var told = false, fresh = true  // phones told it's off; taps from before (stale) still queued
        while true {
            guard DispatchQueue.main.sync(execute: { show.webOn }) else {
                if !told { told = post(["state": ["webOff": true, "status": "Off the web on the Mac"], "flush": true]) != nil }
                fresh = true
                Thread.sleep(forTimeInterval: 1)
                continue
            }
            told = false
            let looking = Date() < lookingUntil
            var body: [String: Any] = ["wait": looking ? Self.lookingWait : 0]
            let (state, auth): ([String: Any]?, [String: AnyHashable]) = DispatchQueue.main.sync {
                if looking { show.phoneWatching = Date() }
                return (looking ? show.webState() : nil, WebAuth.shared.relayCheck)
            }
            var stateData: Data?
            if var state {
                if let e = state["energy"] as? Double { state["energy"] = (e * 20).rounded() / 20 }
                stateData = try? JSONSerialization.data(withJSONObject: state, options: .sortedKeys)
                if stateData != sentState || Date().timeIntervalSince(sentStateAt) > 60 { body["state"] = state }  // and kept alive in Redis
            }
            if auth != sentAuth { body["auth"] = auth }
            if fresh { body["flush"] = true }
            guard let taps = post(body) else {
                Thread.sleep(forTimeInterval: 5)  // offline or the relay is down: try again shortly
                continue
            }
            fresh = false
            if body["auth"] != nil { sentAuth = auth }
            if body["state"] != nil { sentState = stateData; sentStateAt = Date() }
            if !taps.isEmpty {
                lookingUntil = Date().addingTimeInterval(30)
                let real = taps.filter { $0["action"] as? String != "wake" }
                if !real.isEmpty { DispatchQueue.main.sync { for t in real { show.perform(t) } } }
            } else if !looking {
                // Idle: the next check in 10 s, sooner if the switch goes off.
                for _ in 0..<Int(Self.idleEvery) where DispatchQueue.main.sync(execute: { show.webOn }) { Thread.sleep(forTimeInterval: 1) }
            }
        }
    }

    private func post(_ body: [String: Any]) -> [[String: Any]]? {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(secret, forHTTPHeaderField: "X-Mac-Secret")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body, options: .sortedKeys)  // the same state reads the same
        let done = DispatchSemaphore(value: 0)
        var taps: [[String: Any]]?
        session.dataTask(with: req) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200, let data,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                taps = json["taps"] as? [[String: Any]] ?? []
            }
            done.signal()
        }.resume()
        done.wait()
        return taps
    }
}

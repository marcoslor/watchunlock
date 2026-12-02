import Foundation

/// R4 soak: one sign request every `intervalSec` seconds for `minutes` minutes
/// against the watch, reconnecting on failure, and a final success-rate /
/// latency summary. Designed to run with the watch screen off.
func soak(minutes: Int, intervalSec: Int) {
    let ble = WatchBleCentral()
    let digest = Data(repeating: 0x42, count: 32)
    var total = 0, ok = 0, fail = 0, reconnects = 0
    var latencies = [UInt64]()

    func connect() -> Bool {
        let scan = ble.scan(timeout: 25)
        guard case .success(let p) = scan else { return false }
        let prep = ble.connectAndPrepare(p, timeout: 25)
        guard case .success = prep else { return false }
        return true
    }

    var connected = connect()
    print("SOAK start minutes=\(minutes) interval=\(intervalSec)s connected=\(connected)")
    fflush(stdout)
    let end = Date().addingTimeInterval(Double(minutes) * 60)
    var first = true
    while Date() < end {
        if !first { Thread.sleep(forTimeInterval: Double(intervalSec)) }
        first = false
        if Date() >= end { break }
        total += 1
        let t0 = DispatchTime.now().uptimeNanoseconds
        var success = false
        var why = "not connected"
        if connected {
            switch ble.sign(digest: digest, variant: 0, timeout: 15) {
            case .success:
                success = true
                latencies.append((DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000)
                ok += 1
            case .failure(let e):
                why = String(describing: e)
            }
        }
        if !success {
            fail += 1
            if connected { ble.disconnect() }
            usleep(500_000)
            reconnects += 1
            connected = connect()
        }
        let lat = success ? Int64((DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000) : -1
        print("SOAK [\(Int(Date().timeIntervalSince1970))] req=\(total) ok=\(ok) fail=\(fail) lat=\(lat)ms connected=\(connected)" + (success ? "" : " why=\(why)"))
        fflush(stdout)
    }
    let s = latencies.sorted()
    let p50 = s.isEmpty ? 0 : s[s.count / 2]
    let p95 = s.isEmpty ? 0 : s[min(s.count - 1, Int((Double(s.count - 1) * 0.95).rounded()))]
    let rate = total > 0 ? Double(ok) / Double(total) * 100 : 0
    print(String(format: "SOAK DONE total=%d ok=%d fail=%d success=%.1f%% reconnects=%d p50=%llums p95=%llums",
                 total, ok, fail, rate, reconnects, p50, p95))
    fflush(stdout)
}

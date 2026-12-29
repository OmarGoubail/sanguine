import Darwin
import Foundation
import SanguineMobile

#if !targetEnvironment(simulator)
#error("Run this check inside iOS Simulator")
#endif

struct Page: Codable, Equatable {
    let progress: String
    let text: String
    let pixels: Data
    let width: Int
    let height: Int
}

alarm(20)
let args = CommandLine.arguments
let reader = try MobileReader(path: args[1], fontPrefix: args[2])
let saved = URL(fileURLWithPath: args[3])

func request(_ op: String, progress: String = "", width: Int = 320, height: Int = 400) throws -> Data {
    let json = try JSONSerialization.data(withJSONObject: [
        "op": op, "progress": progress, "width": width, "height": height, "margin": 20, "size": 20,
    ])
    return try reader.request(json)
}

func page(_ op: String, progress: String = "", width: Int = 320, height: Int = 400) throws -> Page {
    let data = try request(op, progress: progress, width: width, height: height)
    let result = try JSONDecoder().decode(Page.self, from: data)
    precondition(result.width == width && result.height == height && result.pixels.count == width * height)
    precondition(result.pixels.contains { $0 < 128 } && result.pixels.contains(255))
    print("PID \(getpid()) \(op) \(result.progress.prefix(20)) \(result.pixels.count) gray bytes: \(result.text.prefix(32))")
    return result
}

if args[4] == "dense" {
    // The pixels fit, but the cells push this turn beyond the transport limit.
    let first = try page("open")
    let smallType = Data(#"{"op":"resize","width":2048,"height":4096,"size":4,"margin":20}"#.utf8)
    let resized = try JSONDecoder().decode(Page.self, from: reader.request(smallType))
    precondition(resized.progress == first.progress && resized.pixels.count == 8_388_608)
    do {
        _ = try request("next")
        preconditionFailure("oversized page was delivered")
    } catch MobileReader.Failure.binding(0) {}
    do {
        _ = try request("resize")
        preconditionFailure("unconfirmed turn left a usable reader")
    } catch MobileReader.Failure.closed {}
    let replacement = try MobileReader(path: args[1], fontPrefix: args[2])
    let json = try JSONSerialization.data(withJSONObject: [
        "op": "open", "progress": first.progress, "width": first.width, "height": first.height, "size": 20, "margin": 20,
    ])
    let recovered = try JSONDecoder().decode(Page.self, from: replacement.request(json))
    precondition(recovered == first)
    print("Oversized cells closed the reader; a fresh handle recovered the confirmed page")
} else if args[4] == "turn" {
    let first = try page("open")
    let intro = try page("next")
    let verse = try page("next")
    precondition(first.text.hasPrefix("Henry Wadsworth Longfellow"))
    precondition(intro.text.hasPrefix("Should you ask me"))
    precondition(verse.progress != intro.progress && verse.pixels != intro.pixels)
    try JSONEncoder().encode(verse).write(to: saved)
} else {
    let verse = try JSONDecoder().decode(Page.self, from: Data(contentsOf: saved))
    let resumed = try page("open", progress: verse.progress)
    precondition(resumed == verse)
    for (op, w, h) in [("open", 3072, 4096), ("resize", 2049, 4096), ("resize", 4097, 320)] {
        let reply = try JSONSerialization.jsonObject(with: request(op, width: w, height: h)) as? [String: Any]
        precondition(reply?["ok"] as? Bool == false)
        let current = try page("resize")
        precondition(current == verse)
    }
    let wrong = String(verse.progress.dropLast()) + (verse.progress.last == "0" ? "1" : "0")
    let refusal = try JSONSerialization.jsonObject(with: request("open", progress: wrong)) as? [String: Any]
    precondition(refusal?["ok"] as? Bool == false)
    let wider = try page("resize", width: 520, height: 600)
    precondition(wider.progress == verse.progress)
    let restored = try page("resize")
    precondition(restored == verse)
    print("Resume, a refused fingerprint and reflow kept the passage and original pixels")

    // Equal lengths alone cannot identify a reply when requests overlap.
    DispatchQueue.concurrentPerform(iterations: 64) { i in
        let start = i.isMultiple(of: 2) ? 0 : 7
        let query = Data("{\"op\":\"quote\",\"start\":\(start),\"end\":\(start + 5)}".utf8)
        let reply = try! JSONSerialization.jsonObject(with: reader.request(query)) as! [String: Any]
        precondition(reply["quote"] as? String == (start == 0 ? "Shoul" : "you a"))
    }
    print("Concurrent equal-length quotes matched their requests")
    reader.close()
    reader.close()
    do {
        _ = try request("next")
        preconditionFailure("request after close")
    } catch MobileReader.Failure.closed {}
}

// Run via scripts/run-traffic-soak.sh. Dates advance synthetically.
// This exercises the parser, feed and expiration policy without opening a socket.
import Foundation
import Darwin

@main @MainActor
struct TrafficSoak {
    static func residentKiB() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        precondition(result == KERN_SUCCESS)
        return info.resident_size / 1024
    }

    static func key(_ id: Int) -> String {
        String(format: "%064llx", Int64(id))
    }

    static func main() async {
        let feed = MeshWideTrafficService()
        let limit = MeshWideTrafficService.capacity
        let start = Date.now
        var total = 0
        var expected: [String] = []
        print("hour,reports,retained,observers,residentKiB")
        for hour in 1...24 {
            for tick in 0..<120 {
                let time = start.addingTimeInterval(Double((hour - 1) * 3600 + tick * 30))
                if hour.isMultiple(of: 6), tick >= 59 {
                    // Advance the expiry deadline manually instead of waiting half an hour.
                    if tick == 119 {
                        feed.expireTraffic(at: time)
                        precondition(feed.packets.isEmpty && feed.observerCount == 0)
                        expected.removeAll()
                    }
                    continue
                }
                let count = hour == 12 && tick == 15 ? 100_100 : 100
                for i in 0..<count {
                    let id = hour.isMultiple(of: 2) ? total : total % 80
                    let observer = key(id)
                    autoreleasepool {
                        let json = #"{"origin_id":"\#(observer)","raw":"1501C201"}"#
                        guard let packet = MeshWideTrafficService.parse(Data(json.utf8), receivedAt: time) else {
                            preconditionFailure("Synthetic report was rejected")
                        }
                        feed.enqueue(packet)
                    }
                    if i >= count - limit { expected.append(observer) }
                    total += 1
                }
                precondition(feed.pendingCount <= limit)
                feed.flush(at: time)
                expected = Array(expected.suffix(limit))
                precondition(feed.pendingCount == 0)
                precondition(feed.packets.map(\.observerKeyHex) == expected)
                precondition(feed.observerCount == Set(expected).count)
                await Task.yield()
            }
            print("\(hour),\(total),\(feed.packets.count),\(feed.observerCount),\(residentKiB())")
            if hour.isMultiple(of: 4) {
                feed.clearTraffic()
                expected.removeAll()
                precondition(feed.packets.isEmpty && feed.pendingCount == 0 && feed.observerCount == 0)
            }
        }
        precondition(total == 363_600)
        print("PASS: 24 simulated hours, \(total) reports, 4 quiet intervals, 6 clears")
    }
}

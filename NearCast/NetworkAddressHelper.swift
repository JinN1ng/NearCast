import CoreImage
import CoreImage.CIFilterBuiltins
import Darwin
import UIKit

struct LocalNetworkEndpoint: Identifiable, Equatable {
    let id: String
    let interfaceName: String
    let label: String
    let ipAddress: String
    let priority: Int

    func urlString(port: Int = 8080) -> String {
        "http://\(ipAddress):\(port)"
    }
}

enum NetworkAddressHelper {
    static func localEndpoints() -> [LocalNetworkEndpoint] {
        var results: [LocalNetworkEndpoint] = []
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?

        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            return []
        }
        defer { freeifaddrs(ifaddrPointer) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            defer { ptr = current.pointee.ifa_next }

            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp && isRunning && !isLoopback else { continue }

            guard let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }

            let name = String(cString: current.pointee.ifa_name)
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostname,
                socklen_t(hostname.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard result == 0 else { continue }

            let ip = String(cString: hostname)
            // Ignore link-local 169.254.x.x if we can, or assign very low priority
            let isLinkLocal = ip.hasPrefix("169.254.")

            if name == "en0" {
                results.append(LocalNetworkEndpoint(
                    id: "\(name)-\(ip)",
                    interfaceName: name,
                    label: "Wi-Fi 局域网",
                    ipAddress: ip,
                    priority: isLinkLocal ? 80 : 1
                ))
            } else if name.hasPrefix("bridge") || name.hasPrefix("ap") {
                results.append(LocalNetworkEndpoint(
                    id: "\(name)-\(ip)",
                    interfaceName: name,
                    label: "个人热点直连",
                    ipAddress: ip,
                    priority: isLinkLocal ? 85 : 2
                ))
            } else if name.hasPrefix("en") {
                results.append(LocalNetworkEndpoint(
                    id: "\(name)-\(ip)",
                    interfaceName: name,
                    label: "有线/以太网 (\(name))",
                    ipAddress: ip,
                    priority: isLinkLocal ? 90 : 3
                ))
            }
        }

        // Deduplicate by IP and sort by priority
        var seen = Set<String>()
        return results
            .sorted { $0.priority < $1.priority }
            .filter { seen.insert($0.ipAddress).inserted }
    }

    static func generateQRCode(from string: String) -> UIImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"

        guard let outputImage = filter.outputImage else { return nil }
        let transformed = outputImage.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cgImage = context.createCGImage(transformed, from: transformed.extent) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }
}

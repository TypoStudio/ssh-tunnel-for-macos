import XCTest

final class TunnelTrafficTests: XCTestCase {
    private let header = ",bytes_in,bytes_out,"
    private let direct = SSHTransport(port: 2222, log: "debug1: Connecting to host [10.0.0.1] port 2222.")

    func testOnlyForwardedBytesFromManagedProcess() {
        var sampler = TunnelTrafficSampler(sources: [42: direct])
        let start = [header, "ssh.42,3000,2000,", "tcp4 127.0.0.1:8080<->*:*,,,",
                     "tcp4 10.0.0.2:60000<->10.0.0.1:2222,2000,1500,"]
        for row in start { XCTAssertNil(sampler.consume(row, now: 1)) }

        // Includes a short-lived forward that closed before the next sample.
        let next = [header, "ssh.99,100000,100000,", "tcp4 10.0.0.2:1234<->10.0.0.1:2222,5000,5000,",
                    "ssh.42,6600,5600,", "tcp4 127.0.0.1:8080<->127.0.0.1:2222,1000,500,",
                    "tcp4 10.0.0.2:60000<->10.0.0.1:2222,3100,4600,"]
        XCTAssertEqual(next.compactMap { sampler.consume($0, now: 3) }, [TunnelSpeed(upload: 1250, download: 250)])
    }

    func testIPv6AndProxyAggregation() {
        let proxy = SSHTransport(port: 22, log: "debug1: Executing proxy command: exec ssh jump")
        let ipv6 = SSHTransport(port: 22, log: "debug1: Connecting to host [::1] port 22.")
        var sampler = TunnelTrafficSampler(sources: [1: proxy, 2: ipv6])
        let start = [header, "ssh.1,500,100,", "ssh.2,1600,1500,", "tcp6 ::1.53100<->::1.22,1600,1500,"]
        let next = [header, "ssh.2,2700,2600,", "tcp6 ::1.53100<->::1.22,2400,2000,", "ssh.1,800,200,"]
        for row in start { XCTAssertNil(sampler.consume(row, now: 1)) }
        XCTAssertEqual(next.compactMap { sampler.consume($0, now: 2) }, [TunnelSpeed(upload: 600, download: 700)])
        XCTAssertEqual(next.compactMap { sampler.consume($0, now: 3) }, [TunnelSpeed(upload: 0, download: 0)])
    }

    func testCounterResetAndMissingProcess() {
        var sampler = TunnelTrafficSampler(sources: [1: .proxy, 2: .proxy])
        for row in [header, "ssh.1,1000,1000,", "ssh.2,1000,1000,"] {
            XCTAssertNil(sampler.consume(row, now: 1))
        }
        for row in [header, "ssh.1,10,20,"] { XCTAssertNil(sampler.consume(row, now: 2)) }
        XCTAssertEqual(sampler.consume(header, now: 3), TunnelSpeed(upload: 0, download: 0))
        XCTAssertNil(sampler.consume("ssh.1,210,120,", now: 3))
        XCTAssertEqual(sampler.consume("ssh.2,2000,2000,", now: 3), TunnelSpeed(upload: 200, download: 100))
    }

    func testRateFormatting() {
        XCTAssertEqual(TunnelSpeed.format(0), "0 B/s")
        XCTAssertEqual(TunnelSpeed.format(1250), "1.2 KB/s")
        XCTAssertEqual(TunnelSpeed.format(999_999), "1.0 MB/s")
        XCTAssertEqual(TunnelSpeed.format(12_000_000), "12 MB/s")
    }
}

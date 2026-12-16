import Foundation

enum TunnelType: String, Codable, CaseIterable, Identifiable {
    case local
    case remote
    case dynamic

    var id: String { rawValue }

    var flag: String {
        switch self {
        case .local: "-L"
        case .remote: "-R"
        case .dynamic: "-D"
        }
    }

    var displayName: String {
        switch self {
        case .local: String(localized: "Local (-L)")
        case .remote: String(localized: "Remote (-R)")
        case .dynamic: String(localized: "Dynamic (-D)")
        }
    }
}

struct TunnelEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var type: TunnelType = .local
    var localPort: UInt16 = 0
    var remoteHost: String = "localhost"
    var remotePort: UInt16 = 0
    var bindAddress: String = ""

    var isComplete: Bool {
        guard localPort > 0 else { return false }
        if type == .dynamic { return true }
        return !remoteHost.trimmingCharacters(in: .whitespaces).isEmpty && remotePort > 0
    }

    var sshArgument: String {
        let bind = bindAddress.isEmpty ? "" : "\(bindAddress):"
        switch type {
        case .local, .remote:
            return "\(bind)\(localPort):\(remoteHost):\(remotePort)"
        case .dynamic:
            return "\(bind)\(localPort)"
        }
    }
}

enum AuthMethod: String, Codable, CaseIterable, Identifiable {
    case identityFile
    case password

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .identityFile: String(localized: "Identity File")
        case .password: String(localized: "Password")
        }
    }
}

struct SSHTunnelConfig: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String = ""
    var host: String = ""
    var port: UInt16 = 22
    var username: String = ""
    var authMethod: AuthMethod = .identityFile
    var identityFile: String = ""
    var tunnels: [TunnelEntry] = []
    var autoConnect: Bool = false
    var disconnectOnQuit: Bool = true
    var autoReconnect: Bool = true
    var additionalArgs: String = ""

    var displayLabel: String {
        name.isEmpty ? host : name
    }

    /// `additionalArgs` as ssh arguments, ready to launch with.
    var launchExtraArgs: [String] {
        Self.removingBackgroundFlag(additionalArgs.split(separator: " ").map(String.init))
    }

    private static let noValueFlags = Set("46AaCfGgKkMNnqsTtVvXxYy")
    private static let valueFlags = Set("BbcDEeFIiJLlmOoPpQRSWw")

    /// Drops `-f`, alone or inside a bundle such as `-fN`. With it ssh forks into the
    /// background and the process the app started exits, so the app reports the tunnel
    /// as disconnected while the forked ssh keeps the ports open out of its reach.
    static func removingBackgroundFlag(_ tokens: [String]) -> [String] {
        var result: [String] = []
        var nextIsValue = false
        for token in tokens {
            if nextIsValue {
                result.append(token)
                nextIsValue = false
                continue
            }
            guard token.hasPrefix("-"), token.count > 1, token != "--" else {
                result.append(token)
                continue
            }
            let chars = Array(token.dropFirst())
            var kept = "-"
            for (index, char) in chars.enumerated() {
                if noValueFlags.contains(char) {
                    if char != "f" { kept.append(char) }
                    continue
                }
                // An option taking a value (or one we don't know): the rest is kept verbatim
                kept += String(chars[index...])
                nextIsValue = valueFlags.contains(char) && index == chars.count - 1
                break
            }
            if kept != "-" { result.append(kept) }
        }
        return result
    }

    var isConnectable: Bool {
        !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && tunnels.allSatisfy(\.isComplete)
            && (!tunnels.isEmpty || !additionalArgs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        host = try c.decode(String.self, forKey: .host)
        port = try c.decode(UInt16.self, forKey: .port)
        username = try c.decode(String.self, forKey: .username)
        authMethod = try c.decode(AuthMethod.self, forKey: .authMethod)
        identityFile = try c.decode(String.self, forKey: .identityFile)
        tunnels = try c.decode([TunnelEntry].self, forKey: .tunnels)
        autoConnect = try c.decodeIfPresent(Bool.self, forKey: .autoConnect) ?? false
        disconnectOnQuit = try c.decodeIfPresent(Bool.self, forKey: .disconnectOnQuit) ?? true
        autoReconnect = try c.decodeIfPresent(Bool.self, forKey: .autoReconnect) ?? true
        additionalArgs = try c.decodeIfPresent(String.self, forKey: .additionalArgs) ?? ""
    }

    init() {}
}

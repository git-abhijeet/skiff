import Foundation
import UniformTypeIdentifiers

let workspaceDragType = UTType(exportedAs: "local.personal.PhoneBridge.workspace-files")
struct WorkspaceDragPayload: Codable {
    let left: Bool
    let identity: String
    let parent: String
    let paths: [String]
}

struct MountBinding: Hashable, Sendable {
    let root: URL
    let uuid: String

    func validate() throws {
        var fresh = URL(fileURLWithPath: root.path, isDirectory: true)
        fresh.removeAllCachedResourceValues()
        let values = try fresh.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeIsInternalKey, .volumeIsLocalKey])
        guard values.volumeUUIDString == uuid, values.volumeIsInternal == false, values.volumeIsLocal == true else {
            throw BridgeError.message("The selected external volume changed or disconnected. Select it again before copying.")
        }
    }
}

struct WorkspaceVolume: Equatable, Identifiable, Sendable {
    let root: URL
    let name: String
    let uuid: String
    var id: String { uuid + ":" + root.path }
    var displayName: String { name == root.lastPathComponent ? name : name + " (" + root.lastPathComponent + ")" }
    var binding: MountBinding { MountBinding(root: root, uuid: uuid) }

    static func discover() -> [WorkspaceVolume] {
        let keys: Set<URLResourceKey> = [.volumeUUIDStringKey, .volumeNameKey, .volumeIsInternalKey, .volumeIsLocalKey]
        return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]) ?? []).compactMap { root in
            guard let values = try? root.resourceValues(forKeys: keys), values.volumeIsInternal == false,
                  values.volumeIsLocal == true, let uuid = values.volumeUUIDString, !uuid.isEmpty else { return nil }
            return WorkspaceVolume(root: root, name: values.volumeName ?? root.lastPathComponent, uuid: uuid)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct WorkspacePhone: Equatable, Sendable {
    let id: String
    let name: String
    let network: Bool
}

enum WorkspaceEndpoint: Equatable {
    case mac
    case drive(WorkspaceVolume)
    case phone(WorkspacePhone)
    case unavailable(String)

    var isPhone: Bool { if case .phone = self { return true }; return false }
    var title: String {
        switch self {
        case .mac: return "This Mac / folder"
        case .drive(let drive): return drive.displayName
        case .phone(let phone): return phone.name
        case .unavailable: return "Disconnected folder - choose storage"
        }
    }
    var mount: MountBinding? { if case .drive(let drive) = self { return drive.binding }; return nil }
}

enum USBDeviceDiscovery {
    static func parse(_ output: String) -> (phones: [Phone], unauthorized: Bool) {
        var phones: [Phone] = []
        var unauthorized = false
        for line in output.split(separator: "\n") {
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard fields.count >= 2, !line.hasPrefix("List"), !line.hasPrefix("*") else { continue }
            if fields[1] == "unauthorized" { unauthorized = true }
            if fields[1] == "device" {
                let name = fields.first { $0.hasPrefix("model:") }?.dropFirst(6).replacingOccurrences(of: "_", with: " ") ?? fields[0]
                phones.append(Phone(id: fields[0], name: name))
            }
        }
        return (phones, unauthorized)
    }
}

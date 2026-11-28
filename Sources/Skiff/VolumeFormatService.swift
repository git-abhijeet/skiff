import Foundation

enum VolumeFilesystem: String, CaseIterable, Identifiable, Sendable {
    case exFAT = "ExFAT"
    case fat32 = "MS-DOS FAT32"
    var id: String { rawValue }
    var type: String { self == .exFAT ? "exfat" : "msdos" }
}

struct FormatVolume: Equatable, Identifiable, Sendable {
    let deviceIdentifier: String
    let parentIdentifier: String
    let volumeUUID: String
    let partitionUUID: String
    let deviceTreePath: String
    let parentSize: Int64
    let size: Int64
    let name: String
    let mountPoint: String
    let filesystem: String
    var id: String { deviceIdentifier + ":" + volumeUUID }
    var confirmation: String { "ERASE " + deviceIdentifier }
}

struct VolumeFormatRequest: Sendable {
    let volume: FormatVolume
    let filesystem: VolumeFilesystem
    let name: String

    init(volume: FormatVolume, filesystem: VolumeFilesystem, name: String, confirmation: String) throws {
        guard confirmation == volume.confirmation else { throw BridgeError.message("Type the exact erase confirmation for this volume.") }
        guard Self.validName(name) else { throw BridgeError.message("Use 1-11 uppercase letters, digits, spaces, hyphens or underscores, with no leading hyphen or leading/trailing spaces.") }
        self.volume = volume; self.filesystem = filesystem; self.name = name
    }

    static func validName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("-") && name.utf8.count <= 11 && name == name.trimmingCharacters(in: .whitespacesAndNewlines) &&
            name.unicodeScalars.allSatisfy { (65...90).contains($0.value) || (48...57).contains($0.value) || [32, 45, 95].contains($0.value) }
    }
}

struct VolumeFormatService: Sendable {
    typealias Execute = @Sendable ([String]) async throws -> Data
    let execute: Execute

    static var live: VolumeFormatService {
        VolumeFormatService { arguments in
            try await Task.detached(priority: .userInitiated) {
                Data(try CommandRunner().run("/usr/sbin/diskutil", arguments).utf8)
            }.value
        }
    }

    private struct Listing: Decodable {
        let WholeDisks: [String]
        let AllDisksAndPartitions: [Node]
        struct Node: Decodable { let DeviceIdentifier: String; let Partitions: [Partition]? }
        struct Partition: Decodable { let DeviceIdentifier: String }
    }
    private struct Info: Decodable {
        let DeviceIdentifier: String
        let DeviceNode: String?
        let ParentWholeDisk: String?
        let WholeDisk: Bool?
        let Internal: Bool?
        let BusProtocol: String?
        let VirtualOrPhysical: String?
        let WritableMedia: Bool?
        let WritableVolume: Bool?
        let TotalSize: Int64?
        let MountPoint: String?
        let VolumeName: String?
        let FilesystemType: String?
        let VolumeUUID: String?
        let DiskUUID: String?
        let DeviceTreePath: String?
        let Content: String?
    }

    private func info(_ id: String) async throws -> Info {
        try PropertyListDecoder().decode(Info.self, from: await execute(["info", "-plist", id]))
    }

    func eligibleVolumes() async throws -> [FormatVolume] {
        let list = try PropertyListDecoder().decode(Listing.self, from: await execute(["list", "-plist", "external", "physical"]))
        var result: [FormatVolume] = []
        for node in list.AllDisksAndPartitions where list.WholeDisks.contains(node.DeviceIdentifier) {
            guard node.DeviceIdentifier.range(of: "^disk[0-9]+$", options: .regularExpression) != nil else { continue }
            let parent = try await info(node.DeviceIdentifier)
            for partition in node.Partitions ?? [] {
                guard partition.DeviceIdentifier.range(of: "^disk[0-9]+s[0-9]+$", options: .regularExpression) != nil else { continue }
                if let candidate = Self.candidate(try await info(partition.DeviceIdentifier), parent: parent) { result.append(candidate) }
            }
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func candidate(_ volume: Info, parent: Info) -> FormatVolume? {
        guard parent.WholeDisk == true, parent.Internal == false, parent.BusProtocol == "USB",
              parent.Content == "GUID_partition_scheme",
              let parentKind = parent.VirtualOrPhysical, ["Physical", "Unknown"].contains(parentKind), parent.WritableMedia == true,
              parent.DeviceNode == "/dev/" + parent.DeviceIdentifier,
              volume.WholeDisk == false, volume.Internal == false, volume.BusProtocol == "USB",
              let volumeKind = volume.VirtualOrPhysical, ["Physical", "Unknown"].contains(volumeKind), volume.WritableMedia == true, volume.WritableVolume == true,
              volume.ParentWholeDisk == parent.DeviceIdentifier, volume.DeviceNode == "/dev/" + volume.DeviceIdentifier,
              volume.DeviceIdentifier.hasPrefix(parent.DeviceIdentifier + "s"),
              let mount = volume.MountPoint, mount.hasPrefix("/Volumes/"),
              URL(fileURLWithPath: mount).standardizedFileURL.path == mount,
              let uuid = volume.VolumeUUID, !uuid.isEmpty,
              let partition = volume.DiskUUID, UUID(uuidString: partition) != nil,
              let tree = parent.DeviceTreePath, !tree.isEmpty,
              let size = volume.TotalSize, size > 0,
              let parentSize = parent.TotalSize, parentSize >= size,
              let name = volume.VolumeName, !name.isEmpty,
              let type = volume.FilesystemType, ["exfat", "msdos"].contains(type),
              volume.Content != "EFI" else { return nil }
        return FormatVolume(deviceIdentifier: volume.DeviceIdentifier, parentIdentifier: parent.DeviceIdentifier,
                            volumeUUID: uuid, partitionUUID: partition, deviceTreePath: tree, parentSize: parentSize,
                            size: size, name: name, mountPoint: mount, filesystem: type)
    }

    func format(_ request: VolumeFormatRequest) async throws {
        let eligible = try await eligibleVolumes()
        guard eligible.contains(request.volume) else {
            throw BridgeError.message("The selected volume changed or disconnected. No format command was issued. Select it again.")
        }
        let latestParent = try await info(request.volume.parentIdentifier)
        let latest = try await info(request.volume.deviceIdentifier)
        guard Self.candidate(latest, parent: latestParent) == request.volume else {
            throw BridgeError.message("The volume identity changed immediately before formatting. No format command was issued.")
        }
        try Task.checkCancellation()
        do { _ = try await execute(["eraseVolume", request.filesystem.rawValue, request.name, request.volume.deviceIdentifier]) }
        catch { throw BridgeError.message("Formatting failed and the selected volume may already have changed: \(error.localizedDescription) Inspect it in Disk Utility; no retry was attempted.") }
        do {
            let parent = try await info(request.volume.parentIdentifier)
            let volumeInfo = try await info(request.volume.deviceIdentifier)
            guard let result = Self.candidate(volumeInfo, parent: parent),
                  result.partitionUUID == request.volume.partitionUUID,
                  result.deviceTreePath == request.volume.deviceTreePath,
                  result.parentSize == request.volume.parentSize, result.size == request.volume.size,
                  result.name == request.name, result.filesystem == request.filesystem.type else {
                throw BridgeError.message("Unexpected device, size, volume name or filesystem after formatting.")
            }
        } catch {
            throw BridgeError.message("The format command finished, but its result could not be verified: \(error.localizedDescription) Inspect the drive in Disk Utility; do not retry automatically.")
        }
    }
}

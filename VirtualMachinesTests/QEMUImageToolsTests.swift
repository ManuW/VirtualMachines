//
//  QEMUImageToolsTests.swift
//  VirtualMachinesTests
//

import Foundation
import Testing
@testable import VirtualMachines

@Suite
struct QEMUImageToolsTests {
    @Test func snapshotListParsing() {
        let output = """
        Snapshot list:
        ID      TAG               VM_SIZE                DATE        VM_CLOCK     ICOUNT
        1       snap1                 0 B 2026-12-25 16:39:37  0000:00:00.000          0
        2       before-upgrade    128 MiB 2026-12-24 10:00:00  0000:12:34.567         42
        """

        let snapshots = QEMUImageTools.parseSnapshotList(output)
        #expect(snapshots.count == 2)
        #expect(snapshots[0].id == "1")
        #expect(snapshots[0].tag == "snap1")
        #expect(snapshots[0].date == "2026-12-25 16:39:37")
        #expect(snapshots[1].tag == "before-upgrade")
        #expect(snapshots[1].vmSize == "128 MiB")
    }

    @Test func snapshotNameValidation() {
        #expect(QEMUImageTools.isValidSnapshotName("before-upgrade_1.0"))
        #expect(!QEMUImageTools.isValidSnapshotName(""))
        #expect(!QEMUImageTools.isValidSnapshotName("bad name"))
        #expect(!QEMUImageTools.isValidSnapshotName("bad/name"))
    }

    @Test func snapshotListParsesEmptyOutput() {
        #expect(QEMUImageTools.parseSnapshotList("Snapshot list:\nID TAG VM_SIZE DATE VM_CLOCK ICOUNT\n").isEmpty)
    }

    private static let sampleOVF = """
    <?xml version="1.0" encoding="UTF-8"?>
    <Envelope xmlns="http://schemas.dmtf.org/ovf/envelope/1" xmlns:rasd="http://schemas.dmtf.org/wbem/wscim/1/cim-schema/2/CIM_ResourceAllocationSettingData">
      <VirtualSystem>
        <VirtualHardwareSection>
          <Item>
            <rasd:AllocationUnits>hertz * 10^6</rasd:AllocationUnits>
            <rasd:ElementName>2 virtual CPU(s)</rasd:ElementName>
            <rasd:InstanceID>1</rasd:InstanceID>
            <rasd:ResourceType>3</rasd:ResourceType>
            <rasd:VirtualQuantity>2</rasd:VirtualQuantity>
          </Item>
          <Item>
            <rasd:AllocationUnits>byte * 2^20</rasd:AllocationUnits>
            <rasd:ElementName>1024MB of memory</rasd:ElementName>
            <rasd:InstanceID>2</rasd:InstanceID>
            <rasd:ResourceType>4</rasd:ResourceType>
            <rasd:VirtualQuantity>1024</rasd:VirtualQuantity>
          </Item>
        </VirtualHardwareSection>
      </VirtualSystem>
      <vbox:Machine xmlns:vbox="http://www.virtualbox.org/ovf/machine" OSType="OpenBSD_64">
        <Hardware>
          <Network>
            <Adapter slot="0" enabled="true" MACAddress="080027DE4E19" cable="true" speed="0" type="82540EM"/>
            <Adapter slot="1" enabled="false" MACAddress="080027BD252F" cable="true" speed="0" type="virtio"/>
          </Network>
        </Hardware>
      </vbox:Machine>
    </Envelope>
    """

    @Test func ovfMetadataParsing() {
        let metadata = QEMUOVFParser.parse(Self.sampleOVF)
        #expect(metadata.cpuCount == 2)
        #expect(metadata.memoryBytes == 1024 * 1024 * 1024)
        #expect(metadata.nicModel == .e1000)

        let empty = QEMUOVFParser.parse("<Envelope></Envelope>")
        #expect(empty.isEmpty)
    }

    @Test func readOVFMetadataFromOVA() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "QEMUOVFTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let ovfURL = root.appending(path: "descriptor.ovf")
        try Self.sampleOVF.write(to: ovfURL, atomically: true, encoding: .utf8)
        FileManager.default.createFile(atPath: root.appending(path: "disk.vmdk").path, contents: Data(count: 1024))
        let ovaURL = root.appending(path: "appliance.ova")
        let tar = try await QEMUImageTools.runProcess(
            executable: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: ["-cf", ovaURL.path, "-C", root.path, "descriptor.ovf", "disk.vmdk"]
        )
        #expect(tar.status == 0)

        let metadata = await QEMUImageTools.readOVFMetadata(fromOVA: ovaURL)
        #expect(metadata?.cpuCount == 2)
        #expect(metadata?.memoryBytes == 1024 * 1024 * 1024)
        #expect(metadata?.nicModel == .e1000)
    }

    @Test func snapshotLifecycleWithQEMUImg() async throws {
        guard let installation = try? QEMUInstallation.locate(for: .arm64) else { return }
        let root = FileManager.default.temporaryDirectory
            .appending(path: "QEMUSnapshotTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let diskURL = root.appending(path: "disk.qcow2")
        let create = try await QEMUImageTools.runProcess(
            executable: installation.qemuImgURL,
            arguments: ["create", "-f", "qcow2", diskURL.path, "64M"]
        )
        #expect(create.status == 0)

        try await QEMUImageTools.createSnapshot(named: "base", diskURL: diskURL, installation: installation)
        var snapshots = try await QEMUImageTools.listSnapshots(diskURL: diskURL, installation: installation)
        #expect(snapshots.map(\.tag) == ["base"])

        try await QEMUImageTools.applySnapshot(named: "base", diskURL: diskURL, installation: installation)
        try await QEMUImageTools.deleteSnapshot(named: "base", diskURL: diskURL, installation: installation)
        snapshots = try await QEMUImageTools.listSnapshots(diskURL: diskURL, installation: installation)
        #expect(snapshots.isEmpty)
    }
}

@Suite
@MainActor
struct QEMULibraryTests {
    private func makeInstallation() -> QEMUInstallation? {
        try? QEMUInstallation.locate(for: .arm64)
    }

    private func makeContext() throws -> (root: URL, library: VMLibrary, store: VMStore) {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "QEMULibraryTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = VMStore(rootURL: root.appending(path: "VMs", directoryHint: .isDirectory))
        return (root, VMLibrary(store: store), store)
    }

    private func makeConfiguration(name: String = "QEMU VM") -> VMConfiguration {
        let gigabyte: UInt64 = 1_073_741_824
        let disk = QEMUDisk(fileName: "disk.qcow2", bus: .virtio, sizeBytes: gigabyte)
        return VMConfiguration(
            name: name,
            engine: .qemu,
            qemu: QEMUConfiguration(
                architecture: .arm64,
                displayMode: .headless,
                disks: [disk]
            ),
            cpuCount: 2,
            memoryBytes: 1024 * 1024 * 1024,
            diskSizeBytes: gigabyte,
            networks: [NetworkConfiguration(mode: .nat, macAddress: "02:00:00:00:00:01")],
            media: []
        )
    }

    @Test func createQEMUCreatesDiskAndFirmware() async throws {
        guard let installation = makeInstallation() else { return }
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.root) }

        let gigabyte: UInt64 = 1_073_741_824
        let configuration = makeConfiguration()
        let pending = [QEMUPendingDisk(fileName: "disk.qcow2", sourceURL: nil, sizeBytes: gigabyte)]

        let created = try await context.library.createQEMU(configuration: configuration, pendingDisks: pending)

        let directory = context.library.directoryURL(for: created)
        #expect(created.engine == .qemu)
        #expect(created.qemu.disks.count == 1)
        #expect(created.qemu.disks.first?.sizeBytes == gigabyte)
        #expect(created.diskSizeBytes == gigabyte)
        #expect(FileManager.default.fileExists(atPath: directory.appending(path: "vm.json").path))
        #expect(FileManager.default.fileExists(atPath: directory.appending(path: "disk.qcow2").path))
        #expect(FileManager.default.fileExists(atPath: directory.appending(path: "efi-vars.fd").path))
        #expect(context.library.configurations == [created])

        let formatResult = try await QEMUImageTools.runProcess(
            executable: installation.qemuImgURL,
            arguments: ["info", "--output=json", directory.appending(path: "disk.qcow2").path]
        )
        #expect(formatResult.status == 0)
        #expect(formatResult.stdout.contains("qcow2"))
    }

    @Test func createQEMURejectsMissingDisk() async throws {
        guard makeInstallation() != nil else { return }
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.root) }

        var configuration = makeConfiguration()
        configuration.qemu.disks = []

        await #expect(throws: VMCreationError.self) {
            _ = try await context.library.createQEMU(configuration: configuration, pendingDisks: [])
        }
        #expect(context.library.configurations.isEmpty)
    }

    @Test func createQEMURejectsDuplicateName() async throws {
        guard makeInstallation() != nil else { return }
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.root) }

        let gigabyte: UInt64 = 1_073_741_824
        let pending = [QEMUPendingDisk(fileName: "disk.qcow2", sourceURL: nil, sizeBytes: gigabyte)]
        _ = try await context.library.createQEMU(configuration: makeConfiguration(name: "Lab"), pendingDisks: pending)

        await #expect(throws: VMCreationError.self) {
            _ = try await context.library.createQEMU(configuration: makeConfiguration(name: "lab"), pendingDisks: pending)
        }
        #expect(context.library.configurations.count == 1)
    }

    @Test func importRawAndDeleteKeepsSource() async throws {
        guard let installation = makeInstallation() else { return }
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.root) }

        let source = context.root.appending(path: "source.raw")
        let create = try await QEMUImageTools.runProcess(
            executable: installation.qemuImgURL,
            arguments: ["create", "-f", "raw", source.path, "64M"]
        )
        #expect(create.status == 0)
        let sourceAttributesBefore = try FileManager.default.attributesOfItem(atPath: source.path)

        let configuration = makeConfiguration(name: "Imported")
        let pending = [QEMUPendingDisk(fileName: "source.qcow2", sourceURL: source, sizeBytes: 0)]
        var disk = configuration.qemu.disks[0]
        disk.fileName = "source.qcow2"
        var adjusted = configuration
        adjusted.qemu.disks = [disk]

        let created = try await context.library.createQEMU(configuration: adjusted, pendingDisks: pending)
        let directory = context.library.directoryURL(for: created)
        let imported = directory.appending(path: "source.qcow2")
        #expect(FileManager.default.fileExists(atPath: imported.path))
        #expect(FileManager.default.fileExists(atPath: source.path))
        let sourceAttributesAfter = try FileManager.default.attributesOfItem(atPath: source.path)
        #expect((sourceAttributesBefore[.size] as? NSNumber) == (sourceAttributesAfter[.size] as? NSNumber))

        let info = try await QEMUImageTools.runProcess(
            executable: installation.qemuImgURL,
            arguments: ["info", "--output=json", imported.path]
        )
        #expect(info.stdout.contains("qcow2"))

        try context.library.delete(created)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test func importOVAExtractsAndConverts() async throws {
        guard let installation = makeInstallation() else { return }
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.root) }

        let staging = context.root.appending(path: "ova-staging", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let diskURL = staging.appending(path: "disk.vmdk")
        let create = try await QEMUImageTools.runProcess(
            executable: installation.qemuImgURL,
            arguments: ["create", "-f", "raw", diskURL.path, "16M"]
        )
        #expect(create.status == 0)
        let ovaURL = context.root.appending(path: "appliance.ova")
        let tar = try await QEMUImageTools.runProcess(
            executable: URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: ["-cf", ovaURL.path, "-C", staging.path, "disk.vmdk"]
        )
        #expect(tar.status == 0)

        var configuration = makeConfiguration(name: "OVA Appliance")
        configuration.qemu.disks = [QEMUDisk(fileName: "appliance.qcow2", bus: .virtio, sizeBytes: 0)]
        let pending = [QEMUPendingDisk(fileName: "appliance.qcow2", sourceURL: ovaURL, sizeBytes: 0)]

        let created = try await context.library.createQEMU(configuration: configuration, pendingDisks: pending)
        let directory = context.library.directoryURL(for: created)
        let imported = directory.appending(path: "appliance.qcow2")
        #expect(FileManager.default.fileExists(atPath: imported.path))
        #expect(created.qemu.disks.first?.sizeBytes ?? 0 > 0)
        #expect(FileManager.default.fileExists(atPath: ovaURL.path))

        let info = try await QEMUImageTools.runProcess(
            executable: installation.qemuImgURL,
            arguments: ["info", "--output=json", imported.path]
        )
        #expect(info.stdout.contains("qcow2"))
    }

    @Test func updateQEMUAddsSecondDisk() async throws {
        guard makeInstallation() != nil else { return }
        let context = try makeContext()
        defer { try? FileManager.default.removeItem(at: context.root) }

        let gigabyte: UInt64 = 1_073_741_824
        let pending = [QEMUPendingDisk(fileName: "disk.qcow2", sourceURL: nil, sizeBytes: gigabyte)]
        let created = try await context.library.createQEMU(configuration: makeConfiguration(), pendingDisks: pending)

        var updated = created
        updated.name = "Renamed"
        updated.qemu.disks.append(QEMUDisk(fileName: "extra.qcow2", bus: .virtio, sizeBytes: gigabyte))
        updated.cpuCount = 4

        try await context.library.updateQEMU(
            updated,
            pendingDisks: [QEMUPendingDisk(fileName: "extra.qcow2", sourceURL: nil, sizeBytes: gigabyte)]
        )

        let directory = context.library.directoryURL(for: created)
        #expect(FileManager.default.fileExists(atPath: directory.appending(path: "extra.qcow2").path))
        let saved = try #require(context.library.configurations.first { $0.id == created.id })
        #expect(saved.name == "Renamed")
        #expect(saved.cpuCount == 4)
        #expect(saved.qemu.disks.count == 2)
        #expect(saved.qemu.disks[1].sizeBytes == gigabyte)
        #expect(saved.diskSizeBytes == 2 * gigabyte)
    }
}

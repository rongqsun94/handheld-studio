import CryptoKit
import Foundation
import ROMCatalog
import StudioCoreSupport
import Testing
@testable import HandheldStudio

@Suite
struct PortableSnapshotContractTests {
    @Test
    func stateInputDigestMatchesTheProvisionerWithMixedCaseAndNumericKeys() {
        let inputs: [String: Any] = [
            "patchSourceVerifierSHA256": "helper",
            "patches": ["A/source二.patch": "mixed-case", "a/source1.patch": "lowercase",
                        "patch10.patch": "ten", "patch2.patch": "two"],
            "recipe": ["core.sh", "--verified"],
            "capabilities": ["ignored by the state digest"],
        ]
        #expect(CoreArtifactProvenance.normalizedStateHash(in: ["inputs": inputs]) ==
                "b16816d927777a14d146049e58970fb61adc143236069348a9f8297bd1020437")
    }

    @Test
    func portableStateFormatOnlyExtendsSnapshotMatching() {
        let rebuilt = StateCompatibility(buildID: "new build", platform: .gba, stateFormat: .mgba)
        #expect(rebuilt.snapshotMatch("old build", stateFormat: .mgba) == .compatibleBuild)
        #expect(rebuilt.snapshotMatch("old build", stateFormat: .melonDS) == .incompatible)
        #expect(rebuilt.snapshotMatch("old build") == .incompatible)
        #expect(rebuilt.snapshotMatch("new build") == .sameBuild)
        #expect(!rebuilt.acceptsReplay("old build"))
        #expect(rebuilt.acceptsReplay("new build"))

        let unverified = StateCompatibility(buildID: "new build", platform: .gba)
        #expect(unverified.snapshotMatch("old build", stateFormat: .mgba) == .incompatible)

        let wrongPlatform = StateCompatibility(buildID: "new build", platform: .ds, stateFormat: .mgba)
        #expect(wrongPlatform.stateFormat == nil)
        #expect(wrongPlatform.snapshotMatch("old build", stateFormat: .mgba) == .incompatible)
        #expect(wrongPlatform.snapshotMatch("new build") == .sameBuild)
    }

    @Test
    func previewAndLoadUseIdenticalPortableChecks() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let location = root.appending(path: "Slot 1.state")
        let store = SnapshotStore(compatibility: StateCompatibility(buildID: "new", platform: .gba, stateFormat: .mgba),
                                  acceptedROMs: ["this ROM"], alternateThreeDSBackup: false)
        let formatCases: [(CoreStateFormat?, String, Bool)] = [
            (.mgba, "this ROM", true),
            (.mgba, "other ROM", false),
            (.melonDS, "this ROM", false),
            (nil, "this ROM", false),
        ]
        for (format, rom, accepted) in formatCases {
            let snapshot = Snapshot(coreID: "old", romID: rom, date: .now, bytes: Data([5, 8]), preview: nil,
                                    coreStateFormat: format)
            try SnapshotStore.write(snapshot, to: location)
            #expect((store.preview(of: 1, at: location) != nil) == accepted)
            if accepted {
                #expect(try store.read(from: location).bytes == snapshot.bytes)
            } else {
                #expect(throws: SnapshotStore.Failure.self) { try store.read(from: location) }
            }
        }

        let wrongVersion: [String: Any] = [
            "coreID": "old", "romID": "this ROM", "date": 0, "bytes": "CAU=",
            "coreStateFormat": "mgba-0756cfb/v999",
        ]
        try JSONSerialization.data(withJSONObject: wrongVersion).write(to: location)
        #expect(store.preview(of: 1, at: location) == nil)
        #expect(throws: SnapshotStore.Failure.self) { try store.read(from: location) }
    }

    @Test
    func localArtifactContractRequiresMatchingDigestAndReceipt() throws {
        let fixture = try ReceiptFixture()
        defer { fixture.cleanup() }
        try fixture.write(fixture.local, to: fixture.receiptURL)

        let validated = try #require(CoreArtifactProvenance.verified(at: fixture.library, digest: fixture.digest))
        #expect(validated.portableStateFormat() == fixture.portableFormat)
        #expect(validated.portableStateFormat(native: .invalid) == nil)
        #expect(validated.portableStateFormat(native: .declared(stateFormat: nil, capabilities: 7)) == nil)
        #expect(validated.portableStateFormat(native: .declared(stateFormat: .azahar, capabilities: 7)) == nil)
        #expect(validated.portableStateFormat(native: .declared(stateFormat: .mgba, capabilities: 0)) == fixture.portableFormat)
        #expect(validated.portableStateFormat(native: .declared(stateFormat: .mgba, capabilities: 1 << 22)) == nil)
        #expect(validated.portableStateFormat(native: .declared(stateFormat: .mgba, capabilities: 1 << 25)) == nil)
        #expect(validated.portableStateFormat(native: .declared(stateFormat: .mgba, capabilities: 1 << 63)) == nil)

        let envelopeFailures: [(String, Any)] = [
            ("platform", "iPadOS"),
            ("architecture", "other-architecture"),
            ("schemaVersion", 99),
            ("core", "azahar_states"),
            ("sha256", [fixture.library.lastPathComponent: String(repeating: "0", count: 64)]),
        ]
        for (key, value) in envelopeFailures {
            var rejected = fixture.local
            rejected[key] = value
            try fixture.write(rejected, to: fixture.receiptURL)
            #expect(CoreArtifactProvenance.verified(at: fixture.library, digest: fixture.digest) == nil)
        }

        try fixture.write(fixture.local, to: fixture.receiptURL)
        try Data([0xC2]).write(to: fixture.library)
        let changedDigest = SHA256.hash(data: try Data(contentsOf: fixture.library))
        #expect(CoreArtifactProvenance.verified(at: fixture.library, digest: changedDigest) == nil)
    }

    @Test
    func malformedPortableContractDoesNotOverrideHistoricIdentity() throws {
        let fixture = try ReceiptFixture()
        defer { fixture.cleanup() }

        let contractFailures: [(String, Any)] = [
            ("schemaVersion", 99),
            ("stateFormat", "not-validated/v1"),
            ("capabilities", ["gb", "gbc", "gba", "3ds"]),
            ("capabilities", ["gb", "gbc", "gba", "gb"]),
            ("capabilities", "gb"),
            ("stateInputsSHA256", String(repeating: "1", count: 64)),
        ]
        for (key, value) in contractFailures {
            var contract = fixture.contract
            contract[key] = value
            var receipt = fixture.local
            receipt["runtimeContract"] = contract
            try fixture.write(receipt, to: fixture.receiptURL)
            let provenance = try #require(CoreArtifactProvenance.verified(at: fixture.library, digest: fixture.digest))
            #expect(provenance.isPinnedStockMGBA)
            #expect(provenance.portableStateFormat() == nil)
        }

        let inputFailures: [(String, Any)] = [
            ("source", ["https://github.com/libretro/mgba.git", "unverified-revision"]),
            ("recipeSHA256", String(repeating: "1", count: 64)),
            ("patches", ["unproven.patch": String(repeating: "1", count: 64)]),
        ]
        for (key, value) in inputFailures {
            var inputs = fixture.inputs
            inputs[key] = value
            var receipt = fixture.local
            receipt["inputs"] = inputs
            try fixture.write(receipt, to: fixture.receiptURL)
            let unrelated = CoreArtifactProvenance.verified(at: fixture.library, digest: fixture.digest)
            #expect(unrelated?.portableStateFormat() == nil)
        }
    }

    @Test
    func bundledManifestRequiresAUniqueArtifactAndSignedDigest() throws {
        let fixture = try ReceiptFixture()
        defer { fixture.cleanup() }
        var record = fixture.local
        record.removeValue(forKey: "sha256")
        record["bundledSHA256"] = fixture.hexDigest
        let manifest: [String: Any] = [
            "schemaVersion": 1, "platform": "macOS", "architecture": ROMPlatform.coreArchitecture,
            "cores": [record],
        ]
        try fixture.write(manifest, to: fixture.manifestURL)
        let bundled = try #require(CoreArtifactProvenance.verified(at: fixture.library, digest: fixture.digest))
        #expect(bundled.portableStateFormat() == fixture.portableFormat)

        var duplicate = manifest
        duplicate["cores"] = [record, record]
        try fixture.write(duplicate, to: fixture.manifestURL)
        #expect(CoreArtifactProvenance.verified(at: fixture.library, digest: fixture.digest) == nil)

        record.removeValue(forKey: "bundledSHA256")
        record["sourceArtifactSHA256"] = fixture.hexDigest
        var unsignedOnly = manifest
        unsignedOnly["cores"] = [record]
        try fixture.write(unsignedOnly, to: fixture.manifestURL)
        #expect(CoreArtifactProvenance.verified(at: fixture.library, digest: fixture.digest) == nil)
    }

    private struct ReceiptFixture {
        let resources = FileManager.default.temporaryDirectory.appending(path: "handheld-contract-\(UUID())")
        let digest: SHA256.Digest
        let library: URL
        let receiptURL: URL
        let manifestURL: URL

        var hexDigest: String { digest.map { String(format: "%02x", $0) }.joined() }
        var portableFormat: CoreStateFormat? { ROMPlatform.coreArchitecture == "arm64" ? .mgba : nil }
        var inputs: [String: Any] {
            ["source": ["https://github.com/libretro/mgba.git", "0756cfb071bf1031b60777cfa02efa360a015c32"],
             "recipeSHA256": "298a8ca96e6e0ee6642575b24d4efaa2e9dcfe04ffda07686041719276b30f18",
             "capabilities": ["gb", "gbc", "gba"]]
        }
        var contract: [String: Any] {
            ["schemaVersion": 1, "stateFormat": CoreStateFormat.mgba.rawValue, "capabilities": ["gb", "gbc", "gba"],
             "stateInputsSHA256": "a723e5db6d2150492bba274bc6fac4477ee61865d6675cdb34397474cf28735f"]
        }
        var local: [String: Any] {
            ["schemaVersion": 1, "platform": "macOS", "architecture": ROMPlatform.coreArchitecture,
             "core": "mgba", "sha256": [library.lastPathComponent: hexDigest], "inputs": inputs,
             "buildKey": "5c9e2cc70d6b1bba8295d6d38958aa5ab8b7c7e04d1ca45b82c43c20319e4ed8",
             "runtimeContract": contract]
        }

        init() throws {
            let directory = resources.appending(path: "Cores/\(ROMPlatform.coreArchitecture)")
            let metadata = directory.appending(path: ".provenance")
            library = directory.appending(path: "mgba_libretro.dylib")
            receiptURL = metadata.appending(path: "mgba.json")
            manifestURL = resources.appending(path: "CoreProvenance.json")
            let bytes = Data([0xa0, 0xa1, 0xa2])
            digest = SHA256.hash(data: bytes)
            try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
            try bytes.write(to: library)
        }

        func write(_ json: [String: Any], to file: URL) throws {
            try JSONSerialization.data(withJSONObject: json).write(to: file, options: .atomic)
        }

        func cleanup() { try? FileManager.default.removeItem(at: resources) }
    }
}

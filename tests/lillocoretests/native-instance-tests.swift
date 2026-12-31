import Foundation
import Darwin
import Testing
@testable import LilloCore

struct NativeInstanceTests {
    @Test func releasingLeaseUnlocksEvenWhenDescriptorIsDuplicated() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var owner: NativeInstanceLease? = try NativeInstanceLease(directory: root)
        // A child between spawn and exec can retain the same open-file
        // description. Reproduce that kernel lifetime without forking Swift.
        var expected = stat()
        #expect(lstat(root.appendingPathComponent("native-instance.lock").path, &expected) == 0)
        var duplicate: Int32 = -1
        for name in try FileManager.default.contentsOfDirectory(atPath: "/dev/fd") {
            guard let descriptor = Int32(name) else { continue }
            var actual = stat()
            if fstat(descriptor, &actual) == 0, actual.st_ino == expected.st_ino, actual.st_dev == expected.st_dev {
                duplicate = dup(descriptor); break
            }
        }
        #expect(duplicate >= 0)
        defer { if duplicate >= 0 { close(duplicate) } }
        #expect(owner != nil)
        owner = nil
        let replacement = try NativeInstanceLease(directory: root)
        withExtendedLifetime(replacement) {}
    }
    @Test func oneOwnerAcrossTwentyReopensWithoutRewritingLock() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for _ in 0..<20 {
            var owner: NativeInstanceLease? = try NativeInstanceLease(directory: root)
            let lock = root.appendingPathComponent("native-instance.lock")
            let before = try Data(contentsOf: lock)
            #expect(throws: (any Error).self) { try NativeInstanceLease(directory: root) }
            #expect(try Data(contentsOf: lock) == before)
            #expect(owner != nil)
            owner = nil
            let replacement = try NativeInstanceLease(directory: root)
            _ = withExtendedLifetime(replacement) {
                #expect(throws: (any Error).self) { try NativeInstanceLease(directory: root) }
            }
        }
    }
    @Test func competingProcessCannotAcquireUntilOwnerReleases() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var owner: NativeInstanceLease? = try NativeInstanceLease(directory: root)
        func competitor() throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
            process.arguments = ["-MFcntl=:flock", "-e", "open my $f, '+<', $ARGV[0] or die $!; exit(flock($f, LOCK_EX|LOCK_NB) ? 0 : 2)", root.appendingPathComponent("native-instance.lock").path]
            try process.run(); process.waitUntilExit()
            return process.terminationStatus
        }
        #expect(owner != nil)
        #expect(try competitor() == 2)
        owner = nil
        #expect(try competitor() == 0)
    }
    @Test func refusesSymlinkAndPublicLockWithoutChangingTarget() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("preserved")
        try Data("preserve me".utf8).write(to: target)
        let linked = root.appendingPathComponent("linked")
        try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linked.appendingPathComponent("native-instance.lock"), withDestinationURL: target)
        #expect(throws: (any Error).self) { try NativeInstanceLease(directory: linked) }
        #expect(try String(contentsOf: target, encoding: .utf8) == "preserve me")
        let lock = root.appendingPathComponent("native-instance.lock")
        try Data("existing".utf8).write(to: lock)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: lock.path)
        #expect(throws: (any Error).self) { try NativeInstanceLease(directory: root) }
        #expect(try String(contentsOf: lock, encoding: .utf8) == "existing")
    }
}

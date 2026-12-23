import Foundation
@testable import Boreal

/// Builds minimal Windows executables with a real import table.
enum PEFixture {
    static func data(architecture: WindowsExecutableArchitecture = .x86_64, imports: [String] = []) -> Data {
        var data = Data(repeating: 0, count: 0x1000)
        func put(_ value: UInt32, bytes: Int = 4, at offset: Int) {
            for index in 0..<bytes { data[offset + index] = UInt8((value >> UInt32(index * 8)) & 0xff) }
        }
        let is64Bit = architecture == .x86_64
        let peHeader = 0x80
        let optionalHeader = peHeader + 24
        let optionalSize = is64Bit ? 240 : 224
        let directories = optionalHeader + (is64Bit ? 112 : 96)
        let section = optionalHeader + optionalSize
        put(0x5a4d, bytes: 2, at: 0)
        put(UInt32(peHeader), at: 0x3c)
        put(0x4550, at: peHeader)
        put(is64Bit ? 0x8664 : 0x014c, bytes: 2, at: peHeader + 4)
        put(1, bytes: 2, at: peHeader + 6)
        put(UInt32(optionalSize), bytes: 2, at: peHeader + 20)
        put(is64Bit ? 0x20b : 0x10b, bytes: 2, at: optionalHeader)
        put(2, bytes: 2, at: optionalHeader + 68)
        put(16, at: directories - 4)
        put(0x1000, at: directories + 8)
        put(UInt32((imports.count + 1) * 20), at: directories + 12)
        for (offset, value) in [(8, 0xc00), (12, 0x1000), (16, 0xc00), (20, 0x400)] {
            put(UInt32(value), at: section + offset)
        }
        var name = 0x800
        for (index, library) in imports.enumerated() {
            put(UInt32(name - 0x400 + 0x1000), at: 0x400 + index * 20 + 12)
            for byte in library.utf8 { data[name] = byte; name += 1 }
            name += 1
        }
        return data
    }
}

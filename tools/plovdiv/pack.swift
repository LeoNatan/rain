// pack.swift <raw> <out>: keeps the 12-byte header, LZFSE-compresses the rest.
import Foundation

let raw = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let header = raw.prefix(12)
let body = try (raw.dropFirst(12) as NSData).compressed(using: .lzfse) as Data
try (header + body).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
print("packed \(raw.count) → \(header.count + body.count) bytes")

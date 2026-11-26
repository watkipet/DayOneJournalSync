import Darwin
import Foundation

struct SyncError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum Platform: String, CaseIterable, Decodable {
    case dayOne = "day-one"
    case apple = "apple-journal"

    var root: String { self == .dayOne ? "dayOne" : "appleJournal" }
    var other: Platform { self == .dayOne ? .apple : .dayOne }
}

extension XMLElement {
    func attribute(_ name: String) -> String? { attribute(forName: name)?.stringValue }
    func first(_ name: String) -> XMLElement? { elements(forName: name).first }

    func set(_ name: String, _ value: String?) {
        removeAttribute(forName: name)
        if let value, let attribute = XMLNode.attribute(withName: name, stringValue: value) as? XMLNode {
            addAttribute(attribute)
        }
    }

    @discardableResult
    func append(_ name: String, _ text: String? = nil) -> XMLElement {
        let element = XMLElement(name: name, stringValue: text)
        addChild(element)
        return element
    }

    func duplicate() -> XMLElement { copy() as! XMLElement }
}

struct XML {
    let work: URL
    let formats: URL

    func parse(_ data: Data) throws -> XMLDocument {
        let document = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever, .nodePreserveWhitespace])
        guard document.dtd == nil else { throw SyncError("XML document type declarations are unsupported.") }
        return document
    }

    func parseHTML(_ source: URL) throws -> XMLElement {
        let output = work.appendingPathComponent(".html-\(UUID().uuidString).xml")
        try Data().write(to: output)
        defer { try? FileManager.default.removeItem(at: output) }
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        let status = try run("/usr/bin/xmllint", [
            "--html", "--xmlout", "--nonet", "--recover", source.path,
        ], quiet: true, output: handle)
        guard status == 0 else { throw SyncError("Could not read Apple Journal export HTML.") }
        let document = try XMLDocument(contentsOf: output, options: [.nodeLoadExternalEntitiesNever, .nodePreserveWhitespace])
        guard let html = document.rootElement() else { throw SyncError("Could not read Apple Journal export HTML.") }
        return html.duplicate()
    }

    func validate(_ document: XMLDocument, as schema: String) throws {
        let file = work.appendingPathComponent(".validation-\(UUID().uuidString).xml")
        try document.xmlData.write(to: file, options: .atomic)
        defer { try? FileManager.default.removeItem(at: file) }
        let status = try run("/usr/bin/xmllint", [
            "--nonet", "--noout", "--schema",
            formats.appendingPathComponent(schema + ".xsd").path, file.path,
        ], quiet: true)
        guard status == 0 else { throw SyncError("XML failed validation against \(schema).xsd.") }
    }

    func transform(_ root: XMLElement, using stylesheet: String) throws -> XMLDocument {
        let style = formats.appendingPathComponent(stylesheet + ".xsl")
        let workspace = work.appendingPathComponent(".transform-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let source = workspace.appendingPathComponent("source.xml")
        let output = workspace.appendingPathComponent("result.xml")
        try XMLDocument(rootElement: root.duplicate()).xmlData.write(to: source)
        try Data().write(to: output)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        let status = try run("/usr/bin/xsltproc", [
            "--nonet", "--novalid", "--nowrite", "--nomkdir", style.path, source.path,
        ], quiet: true, output: handle)
        guard status == 0 else { throw SyncError("Transformation \(stylesheet) failed.") }
        return try parse(Data(contentsOf: output))
    }
}

@discardableResult
func run(_ executable: String, _ arguments: [String], quiet: Bool = false, input: FileHandle? = nil, output: FileHandle? = nil,
         environment: [String: String]? = nil, timeout: TimeInterval? = nil, errorOutput: FileHandle? = nil) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.environment = environment
    process.standardInput = input ?? FileHandle.nullDevice
    if quiet {
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
    }
    if let output { process.standardOutput = output }
    if let errorOutput { process.standardError = errorOutput }
    let completed = DispatchSemaphore(value: 0)
    if timeout != nil { process.terminationHandler = { _ in completed.signal() } }
    try process.run()
    if let timeout, completed.wait(timeout: .now() + timeout) == .timedOut {
        process.terminate()
        if completed.wait(timeout: .now() + 1) == .timedOut {
            kill(process.processIdentifier, SIGKILL)
        }
        process.waitUntilExit()
        return 124
    }
    process.waitUntilExit()
    return process.terminationStatus
}

func editDate(_ value: String?) -> Date? {
    guard let value, value.hasSuffix("Z") || value.range(of: "[+-][0-9]{2}:[0-9]{2}$", options: .regularExpression) != nil else {
        return nil
    }
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = parser.date(from: value) { return date }
    parser.formatOptions = .withInternetDateTime
    return parser.date(from: value)
}

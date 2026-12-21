import Foundation
import MeetingCore

@MainActor
enum MCP {
    private static let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    private static let tools: [[String: Any]] = [
        tool("search_people", "Find organization directory users before inviting them.", ["query": text, "account": accountProperty], ["query"]),
        tool("list_presets", "List shared local invite presets and their members.", ["account": accountProperty], []),
        tool("create_meeting", "Create a Teams calendar event, send invitations and verify the requested recording settings.",
             ["sentence": ["type": "string", "description": "German meeting sentence. Use instead of title, start, duration, attendees and presets."],
              "account": accountProperty, "title": text, "start": [
                "type": "string",
                "description": "ISO 8601 with an offset, or local HH:mm, tomorrow HH:mm or yyyy-MM-dd HH:mm.",
             ], "duration": ["type": "integer", "minimum": 1, "maximum": 1440, "default": 30],
              "attendees": stringArray, "presets": stringArray,
              "record_automatically": ["type": "boolean", "default": true, "description": "Automatically start recording and transcription together."],
              "recording_language": [
                "type": "string", "enum": RecordingLanguage.allCases.map(\.rawValue),
                "description": "Teams spoken language. Omit to use the Meetings preference (German by default).",
              ],
              "record_video": ["type": "boolean", "description": "Legacy through v0.1.4. False opts out of automatic capture."],
              "record_transcript": ["type": "boolean", "description": "Legacy through v0.1.4. False opts out of automatic capture."],
             ], [],
             annotations: ["readOnlyHint": false, "destructiveHint": false, "idempotentHint": false]),
    ]

    private static let text: [String: Any] = ["type": "string", "minLength": 1]
    private static let accountProperty: [String: Any] = [
        "type": "string", "minLength": 1, "description": "Cached Microsoft 365 UPN. Omit to use the active account.",
    ]
    private static let stringArray: [String: Any] = ["type": "array", "items": text]

    private static func tool(_ name: String, _ description: String, _ properties: [String: Any],
                             _ required: [String], annotations: [String: Bool] = ["readOnlyHint": true]) -> [String: Any] {
        ["name": name, "description": description, "inputSchema": [
            "type": "object", "properties": properties, "required": required, "additionalProperties": false,
        ], "annotations": annotations]
    }

    static func run() async {
        while let line = readLine() {
            let request: Any
            do {
                request = try JSONSerialization.jsonObject(with: Data(line.utf8), options: [.fragmentsAllowed])
            } catch {
                emit(id: NSNull(), error: (-32700, "Parse error"))
                continue
            }
            guard let message = request as? [String: Any], message["jsonrpc"] as? String == "2.0",
                  let method = message["method"] as? String else {
                emit(id: NSNull(), error: (-32600, "Invalid Request"))
                continue
            }
            guard let id = message["id"] else { continue }
            let params = message["params"] as? [String: Any] ?? [:]
            switch method {
            case "initialize":
                guard let requested = params["protocolVersion"] as? String else {
                    emit(id: id, error: (-32602, "Missing protocolVersion"))
                    continue
                }
                emit(id: id, result: [
                    "protocolVersion": versions.contains(requested) ? requested : versions[0],
                    "capabilities": ["tools": [String: Any]()],
                    "serverInfo": ["name": "meeting-creator", "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"],
                ])
            case "ping": emit(id: id, result: [:])
            case "tools/list": emit(id: id, result: ["tools": tools])
            case "tools/call":
                guard let name = params["name"] as? String, tools.contains(where: { $0["name"] as? String == name }) else {
                    emit(id: id, error: (-32602, "Unknown tool"))
                    continue
                }
                do {
                    let result = try await call(name, params["arguments"] as? [String: Any] ?? [:])
                    emit(id: id, result: content(result))
                } catch {
                    emit(id: id, result: content(Authentication.message(error), failed: true))
                }
            default: emit(id: id, error: (-32601, "Method not found"))
            }
        }
    }

    private static func content(_ text: String, failed: Bool = false) -> [String: Any] {
        ["content": [["type": "text", "text": text]], "isError": failed]
    }

    private static func call(_ name: String, _ args: [String: Any]) async throws -> String {
        let account: String? = if args["account"] != nil { try argument("account", from: args) } else { nil }
        let authentication = try Authentication()
        let data: Data
        switch name {
        case "search_people":
            let query = try argument("query", from: args)
            data = try await Commands.json(authentication.search(query, upn: account))
        case "list_presets":
            if let account { try authentication.requireCachedAccount(upn: account) }
            data = try Commands.json(authentication.globalStore().presets())
        case "create_meeting":
            let input = try JSONDecoder().decode(CreateInput.self, from: JSONSerialization.data(withJSONObject: args))
            let result = try await authentication.create(input, upn: account)
            data = try Commands.json(result)
        default: throw MeetingError.message("Unknown tool.")
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func argument(_ key: String, from args: [String: Any]) throws -> String {
        guard let value = args[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MeetingError.message("Provide \(key).")
        }
        return value
    }

    private static func emit(id: Any, result: [String: Any]? = nil, error: (Int, String)? = nil) {
        var response: [String: Any] = ["jsonrpc": "2.0", "id": id]
        if let error { response["error"] = ["code": error.0, "message": error.1] }
        else { response["result"] = result }
        guard var data = try? JSONSerialization.data(withJSONObject: response, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }
}

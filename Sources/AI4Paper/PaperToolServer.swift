import Foundation

/// A private stdio child of Codex. It has the current question's text snapshot,
/// no workspace state, window, user configuration or access to other chats.
enum PaperToolServer {
    static func serve(_ snapshot: String) async throws {
        let tools = try JSONDecoder().decode(ResearchTools.self, from: Data(contentsOf: URL(fileURLWithPath: snapshot)))
        var run = ToolRun(tools)
        while let line = readLine() {
            guard let request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? JSONObject,
                  let id = request["id"] else { continue }
            let params = request["params"] as? JSONObject ?? [:]
            var reply: JSONObject = ["jsonrpc": "2.0", "id": id]
            switch request["method"] as? String {
            case "initialize":
                reply["result"] = [
                    "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                    "capabilities": ["tools": ["listChanged": false]],
                    "serverInfo": ["name": "AI4Paper", "version": "1"]
                ] as JSONObject
            case "ping": reply["result"] = JSONObject()
            case "tools/list":
                reply["result"] = ["tools": tools.definitions.map { definition in
                    var item = definition.definition(key: "inputSchema")
                    item["annotations"] = ["readOnlyHint": true, "destructiveHint": false]
                    return item
                }]
            case "tools/call":
                let name = params["name"] as? String ?? ""
                let args = params["arguments"] as? JSONObject ?? [:]
                do {
                    let result = try await run.call(name, arguments: args)
                    reply["result"] = ["content": [["type": "text", "text": result]]]
                } catch {
                    reply["result"] = ["isError": true, "content": [["type": "text", "text": error.localizedDescription]]] as JSONObject
                }
            default:
                reply["error"] = ["code": -32601, "message": "Method not found"] as JSONObject
            }
            var data = try JSONSerialization.data(withJSONObject: reply)
            data.append(10)
            try FileHandle.standardOutput.write(contentsOf: data)
        }
    }
}

// INPUT: CLI subcommands (hook, mcp, agy, plugins) and stdin JSON payloads from Claude/Codex/Antigravity hooks or MCP clients.
// OUTPUT: Bundled native Swift CLI binary (`Odo.app/Contents/MacOS/odo-cli`) with immediate zero-linger Codex teardown.
// POS: Native companion CLI entrypoint in Sources/TokenBarCLI/main.swift.

import Foundation
import TokenMonitorCore

@main
struct TokenBarCLI {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let cmd = args.first else { printUsage(); exit(0) }
        let codexServer = CodexAppServerActor(idleTimeout: 0)
        let engine = NativeRelayEngine(pairStore: .live, codexAppServer: codexServer)
        let rest = Array(args.dropFirst())

        switch cmd {
        case "hook":    await runHook(args: rest, engine: engine)
        case "mcp":     await runMCPServer(args: rest, engine: engine)
        case "agy":     await runAgyCLI(args: rest)
        case "plugins": runPluginsCLI()
        case "-v", "--version", "version":
            print(appBuild.isEmpty ? "odo-cli \(appVersion)" : "odo-cli \(appVersion) (\(appBuild))")
        case "-h", "--help", "help": printUsage()
        default:
            fputs("Unknown command: \(cmd)\n", stderr); printUsage()
            await codexServer.shutdown(); exit(1)
        }
        await codexServer.shutdown(); fflush(stdout); exit(0)
    }

    private static func printUsage() {
        print("""
        odo-cli — Native Antigravity account manager & cross-agent session relay CLI for Odo.app

        Usage:
          odo-cli hook [--antigravity]         Run UserPromptSubmit / PreInvocation sync hook (reads stdin JSON)
          odo-cli mcp --host <claude|codex|antigravity>
                                               Run stdio JSON-RPC 2.0 MCP server (5 session relay tools)
          odo-cli agy ls                       List saved Antigravity Google accounts (* = active)
          odo-cli agy usage [--json]           Check live 5h/7d quota for every saved account
          odo-cli agy use <ACCOUNT>            Switch Antigravity's active Google account and pin it
          odo-cli agy import [--alias NAME]    Import the account Antigravity is currently signed in with
          odo-cli agy add [--alias NAME] [--hint EMAIL]
                                               Add a Google account via browser OAuth PKCE
          odo-cli agy alias <ACCOUNT> <NAME>   Set a short alias for a saved account
          odo-cli agy rm <ACCOUNT>             Remove a saved account and delete its keychain token
          odo-cli plugins status               Show detected hooks/plugins and legacy agyx/ccx presence
          odo-cli --version                    Print bundled Odo / odo-cli version
        """)
    }

    private static let bundleInfo: NSDictionary? = {
        guard let exeURL = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        let plistURL = exeURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
        return NSDictionary(contentsOf: plistURL)
    }()

    private static let appVersion: String = (bundleInfo?["CFBundleShortVersionString"] as? String)
        ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        ?? "1.0.0"

    private static let appBuild: String = (bundleInfo?["CFBundleVersion"] as? String)
        ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
        ?? ""

    private static func runHook(args: [String], engine: NativeRelayEngine) async {
        let isAgy = args.contains("--antigravity")
        let payload = (try? JSONSerialization.jsonObject(with: FileHandle.standardInput.readDataToEndOfFile()) as? [String: Any]) ?? [:]
        let hostTool: String; let sessionId: String; let inputText: String; let invNum: String?
        if isAgy {
            hostTool = "antigravity"
            sessionId = (payload["conversationId"] as? String) ?? (payload["conversation_id"] as? String) ?? ProcessInfo.processInfo.environment["ANTIGRAVITY_CONVERSATION_ID"] ?? ""
            inputText = (payload["prompt"] as? String) ?? (payload["userPrompt"] as? String) ?? ""
            invNum = (payload["invocationNum"] as? String) ?? (payload["invocationNum"] as? NSNumber)?.stringValue
        } else if let tid = payload["thread_id"] as? String, !tid.isEmpty {
            (hostTool, sessionId, inputText, invNum) = ("codex", tid, (payload["prompt"] as? String) ?? "", nil)
        } else {
            (hostTool, sessionId, inputText, invNum) = ("claude", (payload["session_id"] as? String) ?? (payload["sessionId"] as? String) ?? "", (payload["prompt"] as? String) ?? "", nil)
        }
        guard !sessionId.isEmpty, let out = await engine.pullDeltasForHook(hostTool: hostTool, sessionId: sessionId, inputText: inputText, invocationNum: invNum) else { return }

        var obj: [String: Any]
        if isAgy {
            obj = ["injectSteps": [["systemMessage": ["systemMessage": out.additionalContext]]]]
        } else {
            obj = ["hookSpecificOutput": ["hookEventName": "UserPromptSubmit", "additionalContext": out.additionalContext]]
            if let sys = out.systemMessage { obj["systemMessage"] = sys }
        }
        emitJSONLine(obj)
    }

    private static func runMCPServer(args: [String], engine: NativeRelayEngine) async {
        let host = flag("--host", in: args) ?? "claude"
        let appProp: [String: Any] = ["type": "string", "enum": ["claude", "codex", "antigravity"]]
        let strProp: [String: Any] = ["type": "string"]
        let toolsSpec: [[String: Any]] = [
            ["name": "list_sessions", "description": "List recent sessions across Claude Code, Codex, and Antigravity.", "inputSchema": ["type": "object", "properties": ["query": strProp, "app": appProp]]],
            ["name": "read_session", "description": "Read normalized transcript content from a session in another coding agent.", "inputSchema": ["type": "object", "properties": ["session_id": strProp, "app": appProp, "offset": ["type": "integer"]], "required": ["session_id"]]],
            ["name": "continue_here", "description": "Pull condensed context from another agent's session into this conversation and link them for future sync.", "inputSchema": ["type": "object", "properties": ["session_id": strProp, "app": appProp, "cwd": strProp, "conversation_id": strProp], "required": ["session_id"]]],
            ["name": "send_current_session", "description": "Import and link the current conversation into another coding agent and open it.", "inputSchema": ["type": "object", "properties": ["session_id": strProp, "conversation_id": strProp, "app": appProp]]],
            ["name": "unlink", "description": "Stop syncing a linked conversation pair while keeping every conversation intact.", "inputSchema": ["type": "object", "properties": ["session_id": strProp, "conversation_id": strProp, "app": appProp]]]
        ]

        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8),
                  let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = req["id"] else { continue }
            let method = (req["method"] as? String) ?? ""
            let result: [String: Any]
            switch method {
            case "initialize": result = ["protocolVersion": "2024-11-05", "capabilities": ["tools": [String: Any]()], "serverInfo": ["name": "odo-relay", "version": appVersion]]
            case "ping":       result = [:]
            case "tools/list": result = ["tools": toolsSpec]
            case "tools/call":
                let p = (req["params"] as? [String: Any]) ?? [:]
                let toolName = (p["name"] as? String) ?? ""
                let known = Set(["list_sessions", "read_session", "continue_here", "send_current_session", "unlink"])
                let text = await engine.executeMCPTool(host: host, name: toolName, arguments: (p["arguments"] as? [String: Any]) ?? [:])
                let isErr = !known.contains(toolName) || text.hasPrefix("Error:") || text.hasPrefix("Unknown tool:")
                result = isErr ? ["content": [["type": "text", "text": text]], "isError": true] : ["content": [["type": "text", "text": text]]]
            default:
                emitJSONLine(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found: \(method)"]])
                continue
            }
            emitJSONLine(["jsonrpc": "2.0", "id": id, "result": result])
        }
    }

    private static func emitJSONLine(_ obj: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: data, encoding: .utf8) {
            print(s); fflush(stdout)
        }
    }

    private static func runAgyCLI(args: [String]) async {
        guard let sub = args.first else { printUsage(); return }
        let rest = Array(args.dropFirst())
        func report(_ ok: Bool, _ message: String) {
            if ok { print(message); fflush(stdout) }
            else { fputs("\(message)\n", stderr); fflush(stderr); exit(1) }
        }

        switch sub {
        case "ls":
            let accounts = (try? AgyxAccountStore.live.accounts()) ?? []
            let active = (await AgyxAccountStore.live.slotEmail())?.lowercased()
            if accounts.isEmpty { print("No saved Antigravity accounts. Run `odo-cli agy add` or `import`."); return }
            for (i, a) in accounts.enumerated() { print("\(active == a.email.lowercased() ? "*" : " ") \(i + 1). \(a.email)\(a.alias.map { " (\($0))" } ?? "")") }
        case "usage":
            let quotas = await AgyxCloudAPI.fetchAllAccounts(store: .live, oauthClient: .live)
            if rest.contains("--json") {
                let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
                if let d = try? enc.encode(quotas), let s = String(data: d, encoding: .utf8) { print(s) }
            } else if quotas.isEmpty {
                print("No saved Antigravity accounts. Run `odo-cli agy add` or `import`.")
            } else {
                for (i, q) in quotas.enumerated() {
                    let idx = q.indexNumber ?? (i + 1)
                    if let err = q.errorMessage, !err.isEmpty {
                        print("\(q.isCurrent ? "*" : " ") \(idx). \(q.email)\(q.planName.map { " [\($0)]" } ?? "") — error: \(err)")
                    } else {
                        let p5 = q.remainingFiveHourPercent.map { "\(Int($0.rounded()))%" } ?? "—"
                        let p7 = q.weeklyUsedPercent.map { "\(Int(max(0, 100 - $0).rounded()))%" } ?? "—"
                        print("\(q.isCurrent ? "*" : " ") \(idx). \(q.email)\(q.planName.map { " [\($0)]" } ?? "") — 5h left: \(p5), 7d left: \(p7)")
                    }
                }
            }
        case "use":
            guard let sel = rest.first else { fputs("Usage: odo-cli agy use <ACCOUNT>\n", stderr); exit(1) }
            let r = await AntigravityQuotaCollector.switchAgyxAccount(sel); report(r.ok, r.message)
        case "import":
            let r = await AntigravityQuotaCollector.importCurrentAntigravityAccount(alias: flag("--alias", in: rest)); report(r.ok, r.message)
        case "add":
            let r = await AntigravityQuotaCollector.addAntigravityAccount(alias: flag("--alias", in: rest), hint: flag("--hint", in: rest)) { url in
                print("Opening browser: \(url.absoluteString)"); fflush(stdout)
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/open"); p.arguments = [url.absoluteString]; try? p.run()
            }
            report(r.ok, r.message)
        case "alias":
            guard rest.count >= 2 else { fputs("Usage: odo-cli agy alias <ACCOUNT> <NAME>\n", stderr); exit(1) }
            do { let r = AntigravityQuotaCollector.setAntigravityAccountAlias(email: try await AgyxAccountStore.live.resolveAccount(rest[0]).email, alias: rest[1]); report(r.ok, r.message) }
            catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
        case "rm":
            guard let sel = rest.first else { fputs("Usage: odo-cli agy rm <ACCOUNT>\n", stderr); exit(1) }
            do { let r = await AntigravityQuotaCollector.removeAntigravityAccount(email: try await AgyxAccountStore.live.resolveAccount(sel).email); report(r.ok, r.message) }
            catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
        default:
            fputs("Unknown agy subcommand: \(sub)\n", stderr); exit(1)
        }
    }

    private static func flag(_ name: String, in args: [String]) -> String? {
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        let val = args[i + 1]
        return val.hasPrefix("-") ? nil : val
    }

    private static func runPluginsCLI() {
        let s = NativeRelayEngine.detectPluginStatus()
        let obj: [String: Any] = ["claudeHookActive": s.claudeHookActive, "codexHookActive": s.codexHookActive, "antigravityHookActive": s.antigravityHookActive, "legacyCcxDetected": s.legacyCcxDetected, "legacyAgyxDetected": s.legacyAgyxDetected]
        if let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]), let str = String(data: d, encoding: .utf8) { print(str) }
    }
}

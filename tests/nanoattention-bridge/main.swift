import Foundation

@main @MainActor struct Checks {
    static let program = URL(fileURLWithPath: CommandLine.arguments[1])
    static let root = URL(fileURLWithPath: CommandLine.arguments[2])
    static let model = "nanoattention/flint"
    static let prompt = "A synthetic\nrequest 💬"

    static func main() async throws {
        alarm(30)
        let available = try bridge("ready")
        let models = try await available.models()
        precondition(models.sorted() == [model, "nanoattention/inkling-2-mini"])
        precondition(calls("ready") == ["list_models"])
        let answer = try await bridge("success").ask(model: model, prompt: prompt)
        precondition(answer == "Sunday Miles")
        precondition(calls("success") == ["list_models", "create_chat", "wait_for_turn"])
        let delayed = try await bridge("late").ask(model: model, prompt: prompt)
        precondition(delayed == answer)
        precondition(calls("late") == ["list_models", "create_chat", "wait_for_turn", "wait_for_turn"])
        print("PASS NanoAttention lists only native models and runs the selected model through CodeGraff")
        let unabridged = try await bridge("long").ask(model: model, prompt: prompt)
        precondition(unabridged == answer)
        precondition(calls("long") == ["list_models", "create_chat", "wait_for_turn", "read_chat"])
        print("PASS A truncated turn recovers only the matching full reply, without replaying the prompt")

        try touch("ready/stopped")
        for (scenario, id) in [("ready", model), ("other", "cloud/flint")] {
            let client = try bridge(scenario)
            await expectFailure { try await client.ask(model: id, prompt: prompt) }
            precondition(!calls(scenario).contains("create_chat"))
        }
        precondition(calls("ready") == ["list_models", "list_models"])
        for scenario in ["invalid", "mismatch", "rejected"] {
            let client = try bridge(scenario)
            await expectFailure { try await client.ask(model: model, prompt: prompt) }
            precondition(calls(scenario).filter { $0 == "create_chat" }.count == 1)
        }
        print("PASS Stopped, nonlocal and failed models never fall back, resend or expose error payloads")

        for mode in ["cancel-create", "cancel-wait", "timeout"] {
            let client = try bridge(mode)
            let ask = Task { try await client.ask(model: model, prompt: prompt) }
            if mode == "cancel-create" {
                try await until { calls(mode).contains("create_chat") }
                client.cancel()
                try touch(mode + "/release")
            } else if mode == "cancel-wait" {
                try await until { calls(mode).contains("wait_for_turn") }
                ask.cancel()
            }
            await expectFailure(cancelled: mode != "timeout") { try await ask.value }
            try await until { FileManager.default.fileExists(atPath: root.appendingPathComponent(mode + "/interrupted").path) }
            precondition(calls(mode).filter { $0 == "interrupt_chat" }.count == 1)
            precondition(calls(mode).filter { $0 == "create_chat" }.count == 1)
        }
        print("PASS Early cancellation, task cancellation and timeout interrupt the right CodeGraff chat")
    }

    static func bridge(_ mode: String) throws -> NanoAttentionBridge {
        let folder = root.appendingPathComponent(mode)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return NanoAttentionBridge(program: program, folder: folder, timeout: mode == "timeout" ? 1 : 5)
    }

    static func calls(_ mode: String) -> [String] {
        let path = root.appendingPathComponent(mode + "/calls")
        return ((try? String(contentsOf: path, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    static func touch(_ name: String) throws {
        try Data().write(to: root.appendingPathComponent(name))
    }

    static func until(_ ready: () -> Bool) async throws {
        for _ in 0..<400 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        fatalError("Timed out waiting for the synthetic peer")
    }

    static func expectFailure(cancelled: Bool = false, _ action: () async throws -> String) async {
        do {
            _ = try await action()
            fatalError("Unexpected success")
        } catch {
            precondition((error is CancellationError) == cancelled)
            precondition(!error.localizedDescription.contains("sentinel"))
        }
    }
}

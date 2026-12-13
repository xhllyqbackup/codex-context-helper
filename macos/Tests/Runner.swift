import Foundation

@main
struct TestRunner {
    static func main() throws {
        let started = Date()
        let engine = try ConfigEngineTests.run()
        let models = try ModelManagerTests.run()
        let ui = try UITests.run()
        let bilingual = try BilingualTests.run()
        let result: [String: Any] = ["status": "passed", "config_engine_checks": engine, "model_manager_checks": models, "appkit_ui_checks": ui, "bilingual_checks": bilingual, "total": engine + models + ui + bilingual, "elapsed_seconds": Date().timeIntervalSince(started), "real_config_modified": false, "inference_calls": 0]
        print(String(data: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), encoding: .utf8)!)
    }
}

import AppKit

@main
enum YuraCoreMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        guard let resources = Bundle.main.resourceURL else { return }
        let dataFolder: URL
        do {
            dataFolder = try CoreStoragePaths.resolveDataFolder()
        } catch {
            fputs("\(error.localizedDescription)\n", stderr)
            return
        }
        let config = CoreConfig.load(dataFolder: dataFolder)
        CoreConfig.current = config
        let storage = LocalDataStore(folder: dataFolder)
        let ollama = OllamaService(port: config.ollamaPort)
        let router = EngineRouter([
            CodexEngine(client: CodexClient(workspace: storage.taskWorkspace.appendingPathComponent("Codex Session", isDirectory: true))),
            OpenCodeEngine(service: ollama),
            OllamaEngine(service: ollama)
        ])
        let delegate = YuraApplication(storage: storage, router: router,
                                       webRoot: resources.appendingPathComponent("web", isDirectory: true))
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

import SwiftUI

@main
struct ExampleApp: App {
    @State private var model = ExampleModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
                .task { await model.onLaunch() }
        }
    }
}

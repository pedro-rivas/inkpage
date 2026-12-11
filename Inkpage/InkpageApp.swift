import SwiftUI
import UIKit

@main
struct InkpageApp: App {
    var body: some Scene {
        WindowGroup {
            RootView().ignoresSafeArea()
        }
    }
}

/// The app's screens are UIKit; SwiftUI only hosts the navigation controller.
struct RootView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> UINavigationController {
        let nav = UINavigationController(rootViewController: DocumentListViewController())
        nav.navigationBar.prefersLargeTitles = true
        return nav
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {}
}

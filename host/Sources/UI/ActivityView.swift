import SwiftUI
import UIKit

/// UIActivityViewController wrapper that reports which activity the user picked.
struct ActivitySheet: UIViewControllerRepresentable {
    let items: [Any]
    let onFinish: (String?, Bool, Error?) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { activity, completed, _, error in
            onFinish(activity?.rawValue, completed, error)
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
